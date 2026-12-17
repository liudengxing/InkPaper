-- Candidate only. Apply to an isolated copy first, never on app startup.
BEGIN;
CREATE TABLE public.analytics_retention_runs (
  run_day date PRIMARY KEY,
  nonce uuid UNIQUE NOT NULL,
  started_at timestamptz NOT NULL DEFAULT statement_timestamp(),
  installations integer NOT NULL DEFAULT 0,
  active integer NOT NULL DEFAULT 0,
  batches integer NOT NULL DEFAULT 0,
  backlog boolean NOT NULL DEFAULT false
);
ALTER TABLE public.analytics_retention_runs ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.analytics_retention_runs FROM PUBLIC, anon, authenticated, service_role;

-- The caller cannot supply the cutoff, table names or batch size.
CREATE FUNCTION public.analytics_run_retention(p_nonce uuid, p_issued_at bigint)
RETURNS TABLE (status text, installations integer, active integer, batches integer, backlog boolean)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $job$
DECLARE
  today date := (statement_timestamp() AT TIME ZONE 'Asia/Shanghai')::date;
  a integer;
  b integer;
  receipt public.analytics_retention_runs%ROWTYPE;
BEGIN
  IF p_nonce IS NULL OR p_issued_at IS NULL OR
     abs(extract(epoch FROM statement_timestamp()) - p_issued_at::numeric) > 60 OR
     (to_timestamp(p_issued_at) AT TIME ZONE 'Asia/Shanghai')::date <> today THEN
    RAISE EXCEPTION 'invalid retention request';
  END IF;
  IF NOT pg_try_advisory_xact_lock(178451231, 121617) THEN
    RAISE EXCEPTION 'retention busy';
  END IF;
  -- A failed transaction rolls back both the receipt and every deletion.
  -- A lost HTTP response can be retried without deleting another batch.
  SELECT * INTO receipt FROM public.analytics_retention_runs WHERE run_day = today;
  IF FOUND THEN
    RETURN QUERY SELECT 'already_done'::text, receipt.installations, receipt.active,
                        receipt.batches, receipt.backlog;
    RETURN;
  END IF;
  INSERT INTO public.analytics_retention_runs(run_day, nonce) VALUES (today, p_nonce);
  receipt.installations := 0;
  receipt.active := 0;
  receipt.batches := 0;
  FOR i IN 1..5 LOOP
    SELECT x.deleted_installations, x.deleted_daily_active INTO STRICT a, b
      FROM public.analytics_purge_expired(1000) AS x;
    IF a IS NULL OR b IS NULL OR a NOT BETWEEN 0 AND 1000 OR b NOT BETWEEN 0 AND 1000 THEN
      RAISE EXCEPTION 'unexpected retention counts';
    END IF;
    receipt.installations := receipt.installations + a;
    receipt.active := receipt.active + b;
    receipt.batches := i;
    EXIT WHEN a < 1000 AND b < 1000;
  END LOOP;
  -- SKIP LOCKED can leave expired rows even after a short batch.
  receipt.backlog := EXISTS (SELECT 1 FROM public.analytics_installations
                     WHERE received_at < statement_timestamp() - interval '90 days')
          OR EXISTS (SELECT 1 FROM public.analytics_daily_active
                     WHERE received_at < statement_timestamp() - interval '90 days');
  UPDATE public.analytics_retention_runs AS r
     SET installations = receipt.installations,
         active = receipt.active,
         batches = receipt.batches,
         backlog = receipt.backlog
   WHERE r.run_day = today;
  DELETE FROM public.analytics_retention_runs WHERE run_day < today - 30;
  RETURN QUERY SELECT 'done'::text, receipt.installations, receipt.active,
                      receipt.batches, receipt.backlog;
END;
$job$;
REVOKE ALL ON FUNCTION public.analytics_run_retention(uuid, bigint)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.analytics_run_retention(uuid, bigint) TO service_role;
COMMIT;
