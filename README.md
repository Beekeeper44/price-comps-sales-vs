# Arena Comps

Graded-card comps from the Arena Club marketplace — every card sold (buy now, accepted offer) or auctioned, for PSA, Arena Club, Beckett, SGC and CGC (stored as `csg`).

## Setup

Metabase question: **https://arena-club.metabaseapp.com/question/49804** (paste `sql/comps_question.sql` into it if it isn't already). In its variables panel: `start_date` and `end_date` = **Date** or **Text** (either works); `sport`, `card`, `insert_name`, `set_name`, `parallel`, `card_type_id`, `comp_key`, `ac_number` = **Text**; none required.

### Deploy to Vercel
1. Push this folder to a GitHub repo (or run `npx vercel` inside it).
2. In Vercel: **Add New → Project →** import the repo. Framework preset: **Other**. No build command; output is `public/`.
3. **Settings → Environment Variables:**
   - `METABASE_API_KEY` — required
   - `METABASE_HOST` = `https://arena-club.metabaseapp.com` (already the default)
   - `METABASE_COMPS_QUESTION_ID` = `49804` (already the default)
4. Redeploy. Open the site; `/?demo=1` shows fake data if you want to check the layout without Metabase.

Test the API directly: `https://<your-app>.vercel.app/api/comps?start=2026-09-01&sport=04.%20pokemon`

## How it works

- The question returns one row per sale **plus comp stats** for that card + parallel + grader + grade: `sales_count`, `median_price`, `avg_price`, `low_price`, `high_price`, `last_price`, `last_sold_at`, `median_ev`, `median_vs_ev`, `psa_same_grade_median`, `pct_of_psa_same_grade`, `psa10_median`, `pct_of_psa10`, `graders_sold`. Stats are computed over every matching sale before the 6,000-row limit. Percent columns are fractions — set them to Percent in Metabase.
- `api/comps.js` — proxies the Metabase question (`/api/card/:id/query/json`) and passes the search fields as question variables. Returns the newest 6,000 matching sales (cached 5 min).
- `public/index.html` — the whole app.

### Filters
- Layout: category pills on one row; Card / Insert / Set / Parallel + date presets + Search on the next; grader logos and grades below; everything else under **More filters**.
- **8AC # search:** type an 8AC / card number (`8AC0004441124` or `4441124`) to load every sale that exactly matches that card's set, subset, card and parallel IDs — the card doesn't need to have sold itself. Opens straight into Full when there's one match. Search box order: 8AC #, Set, Insert, Card / player, Parallel.
- **Search (runs the query):** Category pills (Baseball, Basketball, Football, Pokémon, Hockey, Soccer, One Piece, Marvel/DC, Disney, Star Wars, Combat…), Card / player, Insert, Set, Parallel, date range + presets.
- **Instant (on loaded rows):** Grader (logo pills), Grade (10 / 9.5 / 9 / 8.5 / 8 / <8), Sale type, Parallel (base / parallels / numbered), Max /total, price range, seller (customers vs Arena Club), quick text filter.

### Defaults
Dates default to **All**; Compare defaults to **All rows**.

### Sale type
Every price shows how it sold — **Auction**, **Buy now (cart)** or **Offer** (accepted cash offer). Summary cells show the last sale's type plus the mix (e.g. 2 auction · 4 buy now); Full cards show the same per grader; the **Sale** pills (next to the grades) filter by type.

### Price display
**Show: Avg (default) / Median / Low sale / High sale** — switches the number used in Summary and Full, the left-to-right order, and every % comparison (vs top grader, vs PSA, vs EV). Full cards always list all four.

### Tabs
- **Summary** (default) — one row per card + grade (each grade is its own row, with its own description and Full button), sorted by that row's highest price. A column per grader logo shows the price, % vs the highest grader in the row, last sale and number of sales. Click the row or **Full** to open that card at that grade. Each row shows the card's front slab image on the left — the PSA slab when PSA sold at that grade, otherwise the highest-priced grader's slab (click to enlarge front + back). The 8AC number sits under the image — click it to copy. Clicking the image opens a modal with the front and back slab, sale details and the 8AC (also click-to-copy); close with ✕, Esc or clicking outside. Catalog IDs only show in Full. The logo header stays pinned while you scroll. **Compare** pills above the table: All rows · Sold in 2+ graders · PSA vs Arena Club (rows where the exact same card sold in both, at that grade) — each with a count.
- **Full** has a **← Back to Summary** button (or press Esc) that returns to where you were in the list.
- **Full** — card header, then each grade with all five graders across in one row, highest median first (grader with no sales at that grade shown greyed at the end). Each card shows % difference vs the top grader, plus: logo + grade, front and back slab images, median sold, last sale, range, sales, estimated value, % of PSA same grade and PSA 10, sale type, AC #.
- **Sales** — one row per sale with front/back thumbnails and the comp stats from the question. Sortable; CSV export.
- **Grader vs PSA** — each grader's median % of PSA on the same card, parallel and grade.

## Notes
- **Exact matching:** cards are only compared when `set_id`, `subset_id`, `card_type_id` (card) and `parallel_id` all match (pulled from `APP_PROD.ADMIN.CARDS`; empty subset/parallel count as "none"/"base"). This is `comp_key` in the question. Sales missing a set or card ID are never grouped — they still show in Sales, flagged "Not catalog-matched", and Summary says how many were skipped.
- Click a card's row anywhere in Summary (or **Full**) to open it in Full; Full shows the four IDs with copy buttons. "Load every sale" pulls every sale for that exact `comp_key`.
- Offers are only counted when the buyer got exactly one card and sent none back (multi-card offers can't be priced per card).
- Cards with a blank or `invalid_option` grading company are excluded.
- Cards that failed authentication are excluded.
- If a search hits 6,000 rows the app warns you; narrow it or use Full comps.
