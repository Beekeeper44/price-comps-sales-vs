/* =====================================================================
   ARENA COMPS — Metabase question that feeds the Vercel app
   Every graded card sold or auctioned on the Arena Club marketplace
   PSA / Arena Club / Beckett / SGC / CGC — one row per sale, plus comp stats.
   Cards are only compared when they are an EXACT catalog match:
   same set_id + subset_id + card_type_id (card) + parallel_id, then by grader + grade (median, sales, low/high, last
   sale, median EV, % of PSA same grade, % of PSA 10).
   Percent columns are fractions (0.5 = 50%) — format them as Percent.

   Save as a native Snowflake question and set the variable types:
     start_date   -> Date or Text  end_date     -> Date or Text
     sport        -> Text          card         -> Text
     insert_name  -> Text          set_name     -> Text
     parallel     -> Text          card_type_id -> Text
     comp_key     -> Text          ac_number    -> Text
   (none required). Put the saved question's ID in the Vercel env var
   METABASE_COMPS_QUESTION_ID.
   ===================================================================== */
WITH sales AS (
    SELECT
        t.transaction_type,
        t.source_id,
        t.item_id,
        t.amount            AS sale_price,
        t.purchased_at      AS sold_at,
        t.is_ac_seller
    FROM ANALYTICS_PROD.analytics_marts.fct_marketplace_transactions t
    WHERE t.item_category = 'card'
      AND t.transaction_type IN ('add_to_cart', 'auction')

    UNION ALL

    -- Accepted cash offers: only single-card offers with no card sent back
    SELECT
        t.transaction_type,
        t.source_id,
        oi.item_id,
        t.amount,
        t.purchased_at,
        t.is_ac_seller
    FROM ANALYTICS_PROD.analytics_marts.fct_marketplace_transactions t
    JOIN ANALYTICS_PROD.analytics_intermediate.int_marketplace__offer_items oi
      ON oi.offer_id = t.offer_id
     AND oi.recipient_id = t.buyer_id
    WHERE t.transaction_type = 'offer'
      AND t.item_category = 'card'
      AND NOT EXISTS (
          SELECT 1
          FROM ANALYTICS_PROD.analytics_intermediate.int_marketplace__offer_items x
          WHERE x.offer_id = t.offer_id
            AND x.sender_id = t.buyer_id
      )
    QUALIFY COUNT(*) OVER (PARTITION BY t.offer_id) = 1
),

catalog_ids AS (
    -- Exact catalog identity lives on admin.cards (not in the dbt card model)
    SELECT ac.id AS card_id, ac.set_id, ac.subset_id, ac.card_type_id, ac.parallel_id,
           COALESCE(NULLIF(TRIM(ct.set_number), ''), NULLIF(TRIM(ac.set_number), '')) AS set_number   -- card # in the set, e.g. 301
    FROM APP_PROD.ADMIN.CARDS ac
    LEFT JOIN APP_PROD.ADMIN.CARD_TYPES ct
      ON ct.id = ac.card_type_id AND NOT COALESCE(ct._SNOWFLAKE_DELETED, FALSE)
    WHERE NOT COALESCE(ac._SNOWFLAKE_DELETED, FALSE)
),

graded AS (
    SELECT
        c.item_id,
        ci.set_id,
        ci.subset_id,
        COALESCE(ci.card_type_id, c.card_type_id) AS card_type_id,
        ci.parallel_id,
        ci.set_number,
        -- Exact-match key: set + subset + card + parallel (NULL subset/parallel = none/base)
        CASE
            WHEN ci.set_id IS NULL OR COALESCE(ci.card_type_id, c.card_type_id) IS NULL THEN NULL
            ELSE ci.set_id || '|' || COALESCE(ci.subset_id::VARCHAR, 'none') || '|'
                 || COALESCE(ci.card_type_id, c.card_type_id) || '|' || COALESCE(ci.parallel_id::VARCHAR, 'base')
        END AS comp_key,
        c.card_number,
        c.sport_category,
        c.card_year,
        c.brand,
        c.set_name,
        c.card_insert,
        c.player_name,
        c.parallel_name,
        c.parallel_total,
        c.is_rookie,
        c.overall_grade                AS grade,
        c.estimated_value_amount,
        c.grading_company              AS grading_company_raw,
        c.front_slab_picture_url,
        c.back_slab_picture_url,
        c.front_picture_url,
        c.back_picture_url,
        CASE LOWER(TRIM(c.grading_company))
            WHEN 'arena_club'  THEN 'Arena Club'
            WHEN 'arena club'  THEN 'Arena Club'
            WHEN 'psa'         THEN 'PSA'
            WHEN 'beckett'     THEN 'Beckett'
            WHEN 'bgs'         THEN 'Beckett'
            WHEN 'sgc'         THEN 'SGC'
            WHEN 'csg'         THEN 'CGC'      -- CSG = CGC's sports-card label
            WHEN 'cgc'         THEN 'CGC'
        END AS grader
    FROM ANALYTICS_PROD.analytics_intermediate.int_item_cards c
    LEFT JOIN catalog_ids ci ON ci.card_id = c.card_id
    WHERE COALESCE(c.card_authentication_status, '')
          NOT IN ('not_accepted', 'confirmed_altered', 'confirmed_fake')
),

filtered AS (
    SELECT
        s.sold_at,
        s.transaction_type,
        g.grader,
        g.grade,
        s.sale_price,
        g.sport_category,
        g.card_year,
        g.brand,
        g.set_name,
        g.card_insert,
        g.player_name,
        g.parallel_name,
        g.set_id,
        g.subset_id,
        g.parallel_id,
        g.set_number,
        g.comp_key,
        (g.comp_key IS NOT NULL)                             AS is_exact_match,
        -- unmatched cards are never grouped with anything: each sale is its own group
        COALESCE(g.comp_key, 'unmatched|' || s.item_id)      AS group_key,
        g.parallel_total,
        g.is_rookie,
        g.card_type_id,
        g.card_number,
        g.estimated_value_amount,
        s.item_id,
        s.is_ac_seller,
        g.front_slab_picture_url,
        g.back_slab_picture_url,
        g.front_picture_url,
        g.back_picture_url,
        s.source_id
    FROM sales s
    JOIN graded g ON g.item_id = s.item_id
    WHERE g.grader IS NOT NULL
      AND s.sale_price > 0
      -- TO_DATE works whether start_date / end_date are Date or Text variables
      [[ AND s.sold_at >= TO_DATE({{start_date}}) ]]
      [[ AND s.sold_at <  DATEADD(day, 1, TO_DATE({{end_date}})) ]]
      [[ AND g.sport_category = {{sport}} ]]
      [[ AND g.player_name ILIKE '%' || {{card}} || '%' ]]
      [[ AND g.card_insert ILIKE '%' || {{insert_name}} || '%' ]]
      [[ AND g.set_name ILIKE '%' || {{set_name}} || '%' ]]
      [[ AND g.parallel_name ILIKE '%' || {{parallel}} || '%' ]]
      [[ AND g.card_type_id = {{card_type_id}} ]]
      [[ AND g.comp_key = {{comp_key}} ]]
      -- 8AC number (cards.number): return every sale that exactly matches that card's catalog IDs
      [[ AND g.comp_key IN (SELECT gg.comp_key FROM graded gg WHERE gg.card_number = TRY_TO_NUMBER({{ac_number}})) ]]
),

stats AS (
    -- Comp stats for this exact card (set + subset + card + parallel IDs) + grader + grade,
    -- across every sale that matches the filters (computed before LIMIT)
    SELECT
        f.*,
        COUNT(*)              OVER (PARTITION BY f.group_key, f.grader, f.grade) AS sales_count,
        MEDIAN(f.sale_price)  OVER (PARTITION BY f.group_key, f.grader, f.grade) AS median_price,
        AVG(f.sale_price)     OVER (PARTITION BY f.group_key, f.grader, f.grade) AS avg_price,
        MIN(f.sale_price)     OVER (PARTITION BY f.group_key, f.grader, f.grade) AS low_price,
        MAX(f.sale_price)     OVER (PARTITION BY f.group_key, f.grader, f.grade) AS high_price,
        MAX(f.sold_at)        OVER (PARTITION BY f.group_key, f.grader, f.grade) AS last_sold_at,
        FIRST_VALUE(f.sale_price) OVER (
            PARTITION BY f.group_key, f.grader, f.grade
            ORDER BY f.sold_at DESC
        )                                AS last_price,
        MEDIAN(NULLIF(f.estimated_value_amount, 0)) OVER (PARTITION BY f.group_key, f.grader, f.grade) AS median_ev,

        -- PSA reference on the exact same card (same 4 IDs)
        MEDIAN(CASE WHEN f.grader = 'PSA' THEN f.sale_price END)
            OVER (PARTITION BY f.group_key, f.grade)           AS psa_same_grade_median,
        MEDIAN(CASE WHEN f.grader = 'PSA' AND f.grade = 10 THEN f.sale_price END)
            OVER (PARTITION BY f.group_key)                    AS psa10_median,
        COUNT(DISTINCT f.grader)
            OVER (PARTITION BY f.group_key)                    AS graders_sold
    FROM filtered f
)

SELECT
    sold_at,
    transaction_type,
    grader,
    grade,
    sale_price,

    -- comp stats (card + parallel + grader + grade)
    sales_count,
    median_price,
    ROUND(avg_price, 2)                                          AS avg_price,
    low_price,
    high_price,
    last_price,
    last_sold_at,
    median_ev,
    ROUND(median_price / NULLIF(median_ev, 0), 3)                AS median_vs_ev,
    psa_same_grade_median,
    ROUND(median_price / NULLIF(psa_same_grade_median, 0), 3)    AS pct_of_psa_same_grade,
    psa10_median,
    ROUND(median_price / NULLIF(psa10_median, 0), 3)             AS pct_of_psa10,
    graders_sold,

    -- card
    sport_category,
    card_year,
    brand,
    set_name,
    card_insert,
    player_name,
    parallel_name,
    parallel_total,
    is_rookie,
    card_type_id,
    set_id,
    subset_id,
    parallel_id,
    set_number,
    comp_key,
    is_exact_match,
    card_number,
    estimated_value_amount,
    item_id,
    is_ac_seller,
    front_slab_picture_url,
    back_slab_picture_url,
    front_picture_url,
    back_picture_url,
    source_id
FROM stats
ORDER BY sold_at DESC
LIMIT 6000;
