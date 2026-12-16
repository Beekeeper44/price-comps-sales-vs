// Arena Comps — Metabase proxy
// GET /api/comps?start=YYYY-MM-DD&end=YYYY-MM-DD&sport=&card=&insert=&set=&parallel=&card_type_id=&comp_key=&ac=
// Env: METABASE_API_KEY (required); METABASE_HOST (default https://arena-club.metabaseapp.com);
//      METABASE_COMPS_QUESTION_ID (default 49804)

const ROW_LIMIT = 6000; // must match LIMIT in sql/comps_question.sql

// Output columns (order matters — the front end reads these by name)
const COLUMNS = [
  'sold_at', 'transaction_type', 'grader', 'grade', 'sale_price',
  'sales_count', 'median_price', 'avg_price', 'low_price', 'high_price',
  'last_price', 'last_sold_at', 'median_ev', 'median_vs_ev',
  'psa_same_grade_median', 'pct_of_psa_same_grade', 'psa10_median', 'pct_of_psa10', 'graders_sold',
  'sport_category', 'card_year', 'brand', 'set_name', 'card_insert',
  'player_name', 'parallel_name', 'parallel_total', 'is_rookie',
  'card_type_id', 'set_id', 'subset_id', 'parallel_id', 'set_number', 'comp_key', 'is_exact_match',
  'card_number', 'estimated_value_amount', 'item_id', 'is_ac_seller',
  'front_slab_picture_url', 'back_slab_picture_url',
  'front_picture_url', 'back_picture_url', 'source_id'
];

// query-string key -> Metabase template tag
const TEXT_PARAMS = {
  sport: 'sport',
  card: 'card',
  insert: 'insert_name',
  set: 'set_name',
  parallel: 'parallel',
  card_type_id: 'card_type_id',
  comp_key: 'comp_key',
  ac: 'ac_number'
};

// "8AC0004441124", "8ac 4441124", "4441124" -> "4441124"
function normalizeAc(v) {
  const t = String(v).trim().replace(/^8\s*ac/i, '').replace(/\D/g, '').replace(/^0+/, '');
  return t;
}

const DATE_RE = /^\d{4}-\d{2}-\d{2}$/;

// Metabase requires each parameter's template-tag id. Look them up from the
// question once and cache per warm function instance (refreshed every 10 min).
let tagCache = { at: 0, qid: null, tags: null };
const resultCache = new Map();
const RESULT_TTL = 5 * 60 * 1000;
async function getTemplateTags(host, key, questionId) {
  if (tagCache.tags && tagCache.qid === questionId && Date.now() - tagCache.at < 10 * 60 * 1000) return tagCache.tags;
  const r = await fetch(`${host}/api/card/${encodeURIComponent(questionId)}`, { headers: { 'x-api-key': key } });
  const text = await r.text();
  let card; try { card = JSON.parse(text); } catch { card = null; }
  if (!r.ok || !card) throw new Error(`Could not read question ${questionId} (HTTP ${r.status}): ${text.slice(0, 200)}`);
  // Older Metabase: dataset_query.native['template-tags']; newer (MBQL 5): dataset_query.stages[0]['template-tags']
  const dq = card.dataset_query || {};
  const raw = (dq.native && dq.native['template-tags'])
           || (Array.isArray(dq.stages) && dq.stages[0] && dq.stages[0]['template-tags'])
           || {};
  // Newer Metabase returns template-tags as an array of { name, id, ... }; older as { name: {...} }
  const tags = {};
  for (const [k, t] of Object.entries(raw)) {
    if (!t) continue;
    const name = t.name || t['display-name'] || k;
    tags[name] = t;
  }
  tagCache = { at: Date.now(), qid: questionId, tags };
  return tags;
}

function clean(v, max = 120) {
  if (v === undefined || v === null) return '';
  return String(Array.isArray(v) ? v[0] : v).trim().slice(0, max);
}

module.exports = async (req, res) => {
  // Defaults point at the saved comps question; env vars override.
  const host = (process.env.METABASE_HOST || 'https://arena-club.metabaseapp.com').replace(/\/+$/, '');
  const key = process.env.METABASE_API_KEY;
  const questionId = process.env.METABASE_COMPS_QUESTION_ID || '49804';

  if (!key) {
    return res.status(500).json({
      error: 'Missing env var METABASE_API_KEY. Add it in Vercel → Project → Settings → Environment Variables, then redeploy.'
    });
  }

  const q = req.query || {};

  try {
    const tags = await getTemplateTags(host, key, questionId);
    const parameters = [];
    const missing = [];
    // Send each value with the type the question's variable actually has
    // (Date variable -> date/single, Text -> category, Number -> number/=).
    const typeFor = (t, wanted) => {
      const tt = String(t.type || '').toLowerCase();
      if (tt === 'date') return 'date/single';
      if (tt === 'number') return 'number/=';
      if (tt === 'text') return 'category';
      return wanted;
    };
    const add = (tag, wanted, value) => {
      const t = tags[tag];
      if (!t || !t.id) { missing.push(tag); return; }
      const type = typeFor(t, wanted);
      parameters.push({ id: t.id, type, target: ['variable', ['template-tag', tag]], value: type === 'number/=' ? [Number(value)] : value });
    };

    for (const [qs, tag] of [['start', 'start_date'], ['end', 'end_date']]) {
      const v = clean(q[qs], 10);
      if (v && DATE_RE.test(v)) add(tag, 'date/single', v);
    }
    for (const [qs, tag] of Object.entries(TEXT_PARAMS)) {
      let v = clean(q[qs]);
      if (qs === 'ac' && v) v = normalizeAc(v);
      if (v) add(tag, 'category', v);
    }
    if (missing.length) {
      return res.status(400).json({
        error: `Question ${questionId} has no variable named: ${missing.join(', ')}. ` +
               `Variables it has: ${Object.keys(tags).join(', ') || 'none'}. Paste the latest sql/comps_question.sql into the question.`
      });
    }

    // Same search again within 5 min on a warm instance -> answer from memory
    const cacheKey = questionId + '|' + JSON.stringify(parameters);
    const hit = resultCache.get(cacheKey);
    if (hit && Date.now() - hit.at < RESULT_TTL) {
      res.setHeader('Cache-Control', 's-maxage=300, stale-while-revalidate=600');
      res.setHeader('X-Comps-Cache', 'hit');
      return res.status(200).json(hit.payload);
    }

    const body = new URLSearchParams({ parameters: JSON.stringify(parameters) });
    const mbRes = await fetch(`${host}/api/card/${encodeURIComponent(questionId)}/query/json`, {
      method: 'POST',
      headers: {
        'x-api-key': key,
        'Content-Type': 'application/x-www-form-urlencoded'
      },
      body
    });

    const text = await mbRes.text();
    let data;
    try { data = JSON.parse(text); } catch { data = null; }

    if (!mbRes.ok || !Array.isArray(data)) {
      const msg = (data && (data.error || data.message)) || text.slice(0, 400) || `Metabase HTTP ${mbRes.status}`;
      return res.status(502).json({ error: `Metabase: ${msg}` });
    }

    // Export keys are column names or display names ("SOLD_AT", "sold_at", "Sold At"...)
    // -> normalize every key to snake_case lower before mapping.
    const norm = k => String(k).trim().toLowerCase().replace(/[^a-z0-9]+/g, '_').replace(/^_|_$/g, '');
    const rows = data.map(r => {
      const m = {};
      for (const k of Object.keys(r)) m[norm(k)] = r[k];
      return COLUMNS.map(c => (m[c] === undefined ? null : m[c]));
    });

    // If the question ran but none of the expected columns matched, say so instead of showing nothing
    if (data.length) {
      const got = Object.keys(data[0]).map(norm);
      const missing = ['sold_at', 'grader', 'grade', 'sale_price'].filter(c => !got.includes(c));
      if (missing.length) {
        return res.status(502).json({
          error: `Question ${questionId} returned rows, but these columns are missing: ${missing.join(', ')}. ` +
                 `Columns it returned: ${Object.keys(data[0]).join(', ')}. Make sure the question is sql/comps_question.sql.`
        });
      }
    }

    const payload = {
      columns: COLUMNS,
      rows,
      limit: ROW_LIMIT,
      truncated: rows.length >= ROW_LIMIT,
      fetched_at: new Date().toISOString()
    };
    if (resultCache.size > 40) resultCache.delete(resultCache.keys().next().value);
    resultCache.set(cacheKey, { at: Date.now(), payload });
    res.setHeader('Cache-Control', 's-maxage=300, stale-while-revalidate=600');
    res.setHeader('X-Comps-Cache', 'miss');
    return res.status(200).json(payload);
  } catch (err) {
    return res.status(500).json({ error: `Proxy error: ${err.message}` });
  }
};
