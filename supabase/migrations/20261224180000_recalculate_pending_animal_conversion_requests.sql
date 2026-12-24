-- Recalculate only outstanding Animal Rush conversion requests using the active rate.
-- Settled (partial/paid) and cancelled requests remain historical records.
update private.mm_animal_conversion_requests
set animal_coins_due = floor(
      (balance_reserved::numeric * credibility_score::numeric) / 20000
    )::bigint,
    updated_at = pg_catalog.clock_timestamp()
where status = 'pending'
  and animal_coins_due is distinct from floor(
      (balance_reserved::numeric * credibility_score::numeric) / 20000
    )::bigint;

-- Keep the request function's current formula unchanged:
-- at credibility 10, 2,000,000 MM coins = 1,000 Animal Rush coins.
