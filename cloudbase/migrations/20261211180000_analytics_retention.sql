BEGIN;

LOCK TABLE
  public.analytics_installations,
  public.analytics_daily_active
IN ACCESS EXCLUSIVE MODE;

DO $migration$
BEGIN
  IF EXISTS (SELECT 1 FROM public.analytics_installations)
     OR EXISTS (SELECT 1 FROM public.analytics_daily_active) THEN
    RAISE EXCEPTION
      'analytics retention migration requires both analytics tables to be empty';
  END IF;
END;
$migration$;

ALTER TABLE public.analytics_installations
  ADD COLUMN received_at timestamptz NOT NULL
    DEFAULT statement_timestamp();

ALTER TABLE public.analytics_daily_active
  ADD COLUMN received_at timestamptz NOT NULL
    DEFAULT statement_timestamp();

ALTER TABLE public.analytics_daily_active
  DROP CONSTRAINT analytics_daily_active_install_id_fkey;

CREATE INDEX idx_analytics_installations_received_at
  ON public.analytics_installations (received_at);

CREATE INDEX idx_analytics_daily_active_received_at
  ON public.analytics_daily_active (received_at);

CREATE TABLE public.analytics_daily_rollup (
  stat_date    date   NOT NULL,
  platform     text   NOT NULL,
  app_version  text   NOT NULL,
  new_installs bigint NOT NULL,
  dau          bigint NOT NULL,
  PRIMARY KEY (stat_date, platform, app_version),
  CONSTRAINT analytics_daily_rollup_new_installs_chk
    CHECK (new_installs >= 0),
  CONSTRAINT analytics_daily_rollup_dau_chk
    CHECK (dau >= 0)
);

ALTER TABLE public.analytics_daily_rollup ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.analytics_daily_rollup
  FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.analytics_daily_rollup TO service_role;

CREATE OR REPLACE FUNCTION public.analytics_record_install(
  p_install_id uuid,
  p_platform text,
  p_occurred_at timestamptz,
  p_app_version text
) RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
  v_now timestamptz := statement_timestamp();
  v_stat_date date;
  v_install_inserted boolean := false;
BEGIN
  IF p_install_id IS NULL
     OR p_platform IS NULL
     OR p_occurred_at IS NULL
     OR p_app_version IS NULL THEN
    RAISE EXCEPTION 'analytics_record_install arguments must not be null'
      USING ERRCODE = '22004';
  END IF;

  IF p_occurred_at < v_now - interval '30 days' THEN
    RAISE EXCEPTION 'analytics_record_install occurred_at is older than 30 days'
      USING ERRCODE = '22023';
  END IF;

  IF p_occurred_at > v_now + interval '5 minutes' THEN
    RAISE EXCEPTION 'analytics_record_install occurred_at is more than 5 minutes in the future'
      USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.analytics_installations (
    install_id,
    platform,
    first_seen_at,
    last_seen_at,
    first_app_version,
    latest_app_version
  )
  VALUES (
    p_install_id,
    p_platform,
    p_occurred_at,
    p_occurred_at,
    p_app_version,
    p_app_version
  )
  ON CONFLICT (install_id) DO NOTHING
  RETURNING true INTO v_install_inserted;

  IF v_install_inserted IS NOT TRUE THEN
    UPDATE public.analytics_installations AS installation
       SET last_seen_at = GREATEST(installation.last_seen_at, p_occurred_at),
           latest_app_version = CASE
             WHEN p_occurred_at >= installation.last_seen_at THEN p_app_version
             ELSE installation.latest_app_version
           END
     WHERE installation.install_id = p_install_id;
    RETURN;
  END IF;

  v_stat_date := (p_occurred_at AT TIME ZONE 'Asia/Shanghai')::date;

  INSERT INTO public.analytics_daily_rollup (
    stat_date,
    platform,
    app_version,
    new_installs,
    dau
  )
  VALUES (
    v_stat_date,
    p_platform,
    p_app_version,
    1,
    0
  )
  ON CONFLICT (stat_date, platform, app_version) DO UPDATE
    SET new_installs = analytics_daily_rollup.new_installs + 1;
END;
$function$;

CREATE OR REPLACE FUNCTION public.analytics_record_active(
  p_install_id uuid,
  p_platform text,
  p_occurred_at timestamptz,
  p_app_version text
) RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
  v_now timestamptz := statement_timestamp();
  v_stat_date date;
  v_platform text;
  v_receipt_missing boolean;
  v_daily_inserted boolean := false;
  v_existing_first_active_at timestamptz;
  v_existing_app_version text;
  v_existing_platform text;
BEGIN
  IF p_install_id IS NULL
     OR p_platform IS NULL
     OR p_occurred_at IS NULL
     OR p_app_version IS NULL THEN
    RAISE EXCEPTION 'analytics_record_active arguments must not be null'
      USING ERRCODE = '22004';
  END IF;

  IF p_occurred_at < v_now - interval '30 days' THEN
    RAISE EXCEPTION 'analytics_record_active occurred_at is older than 30 days'
      USING ERRCODE = '22023';
  END IF;

  IF p_occurred_at > v_now + interval '5 minutes' THEN
    RAISE EXCEPTION 'analytics_record_active occurred_at is more than 5 minutes in the future'
      USING ERRCODE = '22023';
  END IF;

  v_stat_date := (p_occurred_at AT TIME ZONE 'Asia/Shanghai')::date;

  SELECT installation.platform
    INTO v_platform
    FROM public.analytics_installations AS installation
   WHERE installation.install_id = p_install_id
   FOR SHARE;

  v_receipt_missing := NOT FOUND;

  IF v_receipt_missing THEN
    v_platform := p_platform;
  END IF;

  LOOP
    v_daily_inserted := false;

    INSERT INTO public.analytics_daily_active (
      install_id,
      stat_date,
      first_active_at,
      app_version,
      platform
    )
    VALUES (
      p_install_id,
      v_stat_date,
      p_occurred_at,
      p_app_version,
      v_platform
    )
    ON CONFLICT (install_id, stat_date) DO NOTHING
    RETURNING true INTO v_daily_inserted;

    IF v_daily_inserted IS TRUE THEN
      INSERT INTO public.analytics_daily_rollup (
        stat_date,
        platform,
        app_version,
        new_installs,
        dau
      )
      VALUES (
        v_stat_date,
        v_platform,
        p_app_version,
        0,
        1
      )
      ON CONFLICT (stat_date, platform, app_version) DO UPDATE
        SET dau = analytics_daily_rollup.dau + 1;
      EXIT;
    END IF;

    SELECT
      daily.first_active_at,
      daily.app_version,
      daily.platform
      INTO
        v_existing_first_active_at,
        v_existing_app_version,
        v_existing_platform
      FROM public.analytics_daily_active AS daily
     WHERE daily.install_id = p_install_id
       AND daily.stat_date = v_stat_date
     FOR UPDATE;

    IF NOT FOUND THEN
      CONTINUE;
    END IF;

    IF p_occurred_at >= v_existing_first_active_at THEN
      EXIT;
    END IF;

    IF p_app_version IS DISTINCT FROM v_existing_app_version THEN
      IF v_existing_app_version < p_app_version THEN
        INSERT INTO public.analytics_daily_rollup (
          stat_date,
          platform,
          app_version,
          new_installs,
          dau
        )
        VALUES (
          v_stat_date,
          v_existing_platform,
          v_existing_app_version,
          0,
          0
        )
        ON CONFLICT (stat_date, platform, app_version) DO NOTHING;

        PERFORM 1
          FROM public.analytics_daily_rollup
         WHERE stat_date = v_stat_date
           AND platform = v_existing_platform
           AND app_version = v_existing_app_version
         FOR UPDATE;

        INSERT INTO public.analytics_daily_rollup (
          stat_date,
          platform,
          app_version,
          new_installs,
          dau
        )
        VALUES (
          v_stat_date,
          v_existing_platform,
          p_app_version,
          0,
          0
        )
        ON CONFLICT (stat_date, platform, app_version) DO NOTHING;

        PERFORM 1
          FROM public.analytics_daily_rollup
         WHERE stat_date = v_stat_date
           AND platform = v_existing_platform
           AND app_version = p_app_version
         FOR UPDATE;
      ELSE
        INSERT INTO public.analytics_daily_rollup (
          stat_date,
          platform,
          app_version,
          new_installs,
          dau
        )
        VALUES (
          v_stat_date,
          v_existing_platform,
          p_app_version,
          0,
          0
        )
        ON CONFLICT (stat_date, platform, app_version) DO NOTHING;

        PERFORM 1
          FROM public.analytics_daily_rollup
         WHERE stat_date = v_stat_date
           AND platform = v_existing_platform
           AND app_version = p_app_version
         FOR UPDATE;

        INSERT INTO public.analytics_daily_rollup (
          stat_date,
          platform,
          app_version,
          new_installs,
          dau
        )
        VALUES (
          v_stat_date,
          v_existing_platform,
          v_existing_app_version,
          0,
          0
        )
        ON CONFLICT (stat_date, platform, app_version) DO NOTHING;

        PERFORM 1
          FROM public.analytics_daily_rollup
         WHERE stat_date = v_stat_date
           AND platform = v_existing_platform
           AND app_version = v_existing_app_version
         FOR UPDATE;
      END IF;

      UPDATE public.analytics_daily_rollup
         SET dau = dau - 1
       WHERE stat_date = v_stat_date
         AND platform = v_existing_platform
         AND app_version = v_existing_app_version;

      UPDATE public.analytics_daily_rollup
         SET dau = dau + 1
       WHERE stat_date = v_stat_date
         AND platform = v_existing_platform
         AND app_version = p_app_version;
    END IF;

    UPDATE public.analytics_daily_active
       SET first_active_at = p_occurred_at,
           app_version = p_app_version
     WHERE install_id = p_install_id
       AND stat_date = v_stat_date;
    EXIT;
  END LOOP;

  RETURN v_receipt_missing;
END;
$function$;

CREATE OR REPLACE FUNCTION public.analytics_purge_expired(
  p_batch_size integer DEFAULT 1000
) RETURNS TABLE (
  deleted_installations bigint,
  deleted_daily_active bigint
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
  v_cutoff timestamptz;
  v_deleted_installations bigint;
  v_deleted_daily_active bigint;
BEGIN
  IF p_batch_size IS NULL
     OR p_batch_size < 1
     OR p_batch_size > 10000 THEN
    RAISE EXCEPTION 'analytics_purge_expired batch size must be between 1 and 10000'
      USING ERRCODE = '22023';
  END IF;

  v_cutoff := statement_timestamp() - interval '90 days';

  WITH expired_installations AS (
    SELECT installation.install_id
      FROM public.analytics_installations AS installation
     WHERE installation.received_at < v_cutoff
     ORDER BY installation.received_at, installation.install_id
     LIMIT p_batch_size
     FOR UPDATE OF installation SKIP LOCKED
  )
  DELETE FROM public.analytics_installations AS installation
  USING expired_installations AS expired
  WHERE installation.install_id = expired.install_id;

  GET DIAGNOSTICS v_deleted_installations = ROW_COUNT;

  WITH expired_daily_active AS (
    SELECT daily.install_id, daily.stat_date
      FROM public.analytics_daily_active AS daily
     WHERE daily.received_at < v_cutoff
     ORDER BY daily.received_at, daily.install_id, daily.stat_date
     LIMIT p_batch_size
     FOR UPDATE OF daily SKIP LOCKED
  )
  DELETE FROM public.analytics_daily_active AS daily
  USING expired_daily_active AS expired
  WHERE daily.install_id = expired.install_id
    AND daily.stat_date = expired.stat_date;

  GET DIAGNOSTICS v_deleted_daily_active = ROW_COUNT;

  RETURN QUERY
  SELECT v_deleted_installations, v_deleted_daily_active;
END;
$function$;

REVOKE ALL ON FUNCTION public.analytics_record_install(
  uuid,
  text,
  timestamptz,
  text
) FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.analytics_record_active(
  uuid,
  text,
  timestamptz,
  text
) FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.analytics_purge_expired(integer)
  FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.analytics_record_install(
  uuid,
  text,
  timestamptz,
  text
) TO service_role;

GRANT EXECUTE ON FUNCTION public.analytics_record_active(
  uuid,
  text,
  timestamptz,
  text
) TO service_role;

GRANT EXECUTE ON FUNCTION public.analytics_purge_expired(integer)
  TO service_role;

COMMIT;
