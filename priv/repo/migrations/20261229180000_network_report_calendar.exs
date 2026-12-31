defmodule Delivest.Repo.Migrations.NetworkReportCalendar do
  use Ecto.Migration

  def up do
    execute """
    CREATE OR REPLACE FUNCTION analytics_touch_day(p_branch uuid, p_at timestamp without time zone, p_feature text)
    RETURNS void LANGUAGE plpgsql AS $$
    DECLARE local_day date; network_day date; network_zone text;
    BEGIN
      IF p_branch IS NULL OR p_at IS NULL OR NOT EXISTS (
        SELECT 1 FROM feature_gates f JOIN feature_gates b ON b.feature=f.feature
        WHERE f.feature=p_feature AND f.scope_key='franchise' AND f.enabled
          AND b.scope_key='branch:' || p_branch::text AND b.enabled
      ) THEN RETURN; END IF;
      SELECT (p_at AT TIME ZONE 'UTC' AT TIME ZONE
        COALESCE(i.timezone, (SELECT timezone FROM franchise_settings LIMIT 1), 'Europe/Moscow'))::date
      INTO local_day FROM branches br LEFT JOIN branch_info i ON i.branch_id=br.id
      WHERE br.id=p_branch LIMIT 1;
      IF local_day IS NULL THEN RETURN; END IF;
      network_zone := COALESCE((SELECT timezone FROM franchise_settings LIMIT 1),'Europe/Moscow');
      network_day := (p_at AT TIME ZONE 'UTC' AT TIME ZONE network_zone)::date;
      INSERT INTO analytics_report_states (feature,branch_id,day,revision,inserted_at,updated_at)
      VALUES (p_feature,p_branch,local_day,1,timezone('UTC',now()),timezone('UTC',now()))
      ON CONFLICT (feature,branch_id,day)
      DO UPDATE SET revision=analytics_report_states.revision+1,updated_at=timezone('UTC',now());
      INSERT INTO analytics_report_states (feature,branch_id,day,revision,inserted_at,updated_at)
      VALUES (p_feature || '@network:' || network_zone,p_branch,network_day,1,
        timezone('UTC',now()),timezone('UTC',now()))
      ON CONFLICT (feature,branch_id,day)
      DO UPDATE SET revision=analytics_report_states.revision+1,updated_at=timezone('UTC',now());
    END $$;
    """
  end

  def down do
    execute """
    CREATE OR REPLACE FUNCTION analytics_touch_day(p_branch uuid, p_at timestamp without time zone, p_feature text)
    RETURNS void LANGUAGE plpgsql AS $$
    DECLARE local_day date;
    BEGIN
      IF p_branch IS NULL OR p_at IS NULL OR NOT EXISTS (
        SELECT 1 FROM feature_gates f JOIN feature_gates b ON b.feature=f.feature
        WHERE f.feature=p_feature AND f.scope_key='franchise' AND f.enabled
          AND b.scope_key='branch:' || p_branch::text AND b.enabled
      ) THEN RETURN; END IF;
      SELECT (p_at AT TIME ZONE 'UTC' AT TIME ZONE
        COALESCE(i.timezone,(SELECT timezone FROM franchise_settings LIMIT 1),'Europe/Moscow'))::date
      INTO local_day FROM branches br LEFT JOIN branch_info i ON i.branch_id=br.id
      WHERE br.id=p_branch LIMIT 1;
      IF local_day IS NULL THEN RETURN; END IF;
      INSERT INTO analytics_report_states (feature,branch_id,day,revision,inserted_at,updated_at)
      VALUES (p_feature,p_branch,local_day,1,timezone('UTC',now()),timezone('UTC',now()))
      ON CONFLICT (feature,branch_id,day)
      DO UPDATE SET revision=analytics_report_states.revision+1,updated_at=timezone('UTC',now());
    END $$;
    """
  end
end
