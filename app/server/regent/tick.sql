BEGIN;
SET LOCAL lock_timeout='2s';
SET LOCAL statement_timeout='12s';
WITH ctl AS (
 SELECT * FROM regent_landsraad.config FOR UPDATE NOWAIT
), candidates AS (
 SELECT min(term_id) AS term, min(turn_utc) AS stamp,
        count(DISTINCT term_id) AS terms, sum(proposed_add) AS points,
        string_agg(DISTINCT mode,',') AS modes, max(players) AS online
 FROM regent_landsraad.preview
)
SELECT CASE
 WHEN NOT c.enabled OR NOT c.live THEN '{"status":"disarmed"}'::jsonb
 WHEN NOT EXISTS (SELECT FROM dune.farm_state WHERE alive AND ready AND map='Survival_1')
   THEN '{"status":"Game server offline"}'::jsonb
 WHEN a.online IS NULL OR EXISTS (SELECT FROM dune.farm_state WHERE alive AND ready AND connected_players IS NULL)
   THEN '{"status":"population unknown"}'::jsonb
 WHEN a.terms<>1 THEN '{"status":"no active board"}'::jsonb
 WHEN c.pause_empty AND a.online<1 THEN '{"status":"no confirmed players"}'::jsonb
 WHEN EXISTS(SELECT FROM regent_landsraad.history h WHERE h.term_id=a.term
    AND (h.turn_utc=a.stamp OR h.applied_at AT TIME ZONE 'UTC'>=a.stamp))
    THEN '{"status":"already scored"}'::jsonb
 WHEN coalesce(a.points,0)<=0 THEN jsonb_build_object('status','no moves','modes',a.modes)
 ELSE regent_landsraad.apply_turn(a.term)
 END FROM ctl c CROSS JOIN candidates a;
COMMIT;
