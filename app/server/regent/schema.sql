-- Called with validated psql variables in a single transaction. No game rows are changed.
BEGIN;
SET LOCAL lock_timeout='3s';
SET LOCAL statement_timeout='15s';
SET LOCAL search_path=pg_catalog,dune,pg_temp;
SELECT :'op'='install' AS fresh, :'op'='migrate' AS legacy,
       :'op'='restore' AS restore, :'op'='uninstall' AS remove \gset
\if :fresh
CREATE SCHEMA regent_landsraad;
REVOKE ALL ON SCHEMA regent_landsraad FROM PUBLIC;
CREATE TABLE regent_landsraad.config (
 singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),
 enabled boolean NOT NULL DEFAULT true,
 live boolean NOT NULL DEFAULT false,
 side text NOT NULL DEFAULT 'Both' CHECK(side IN ('Atreides','Harkonnen','Both')),
 difficulty text NOT NULL DEFAULT 'Normal' CHECK(difficulty IN ('Easy','Normal','Hard')),
 pct numeric NOT NULL DEFAULT 8 CHECK(pct>0 AND pct<=100),
 minutes integer NOT NULL DEFAULT 15 CHECK(minutes BETWEEN 1 AND 1440),
 variance integer NOT NULL DEFAULT 25 CHECK(variance BETWEEN 0 AND 100),
 targets integer NOT NULL DEFAULT 3 CHECK(targets BETWEEN 1 AND 3),
 pause_empty boolean NOT NULL DEFAULT true, scale_players boolean NOT NULL DEFAULT false,
 strategic boolean NOT NULL DEFAULT true, defensive boolean NOT NULL DEFAULT true,
 allow_win boolean NOT NULL DEFAULT false, activity boolean NOT NULL DEFAULT true
);
INSERT INTO regent_landsraad.config DEFAULT VALUES;
CREATE TABLE regent_landsraad.history (
 term_id bigint NOT NULL, turn_utc timestamp NOT NULL,
 applied_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 pilot boolean NOT NULL, settings jsonb NOT NULL, moves jsonb NOT NULL,
 PRIMARY KEY(term_id,turn_utc)
);
CREATE UNIQUE INDEX one_pilot ON regent_landsraad.history(pilot) WHERE pilot;
ALTER TABLE regent_landsraad.config
 ADD COLUMN atreides_pct numeric, ADD COLUMN harkonnen_pct numeric,
 ADD CONSTRAINT regent_rates CHECK (
 (atreides_pct IS NULL AND harkonnen_pct IS NULL) OR
 (atreides_pct IS NOT NULL AND harkonnen_pct IS NOT NULL AND
 atreides_pct IN (2,4,8,12,20) AND harkonnen_pct IN (2,4,8,12,20)
 AND difficulty='Normal' AND pct IN (2,4,8,12,20) AND NOT scale_players));
\else
\if :legacy
ALTER SCHEMA edrilia_landsraad RENAME TO regent_landsraad;
ALTER TABLE regent_landsraad.config RENAME CONSTRAINT edrilia_split_presets_v07 TO regent_rates;
DROP FUNCTION regent_landsraad.apply_turn(bigint,boolean);
\elif :restore
ALTER SCHEMA regent_archive RENAME TO regent_landsraad;
\endif
LOCK TABLE regent_landsraad.config IN ACCESS EXCLUSIVE MODE NOWAIT;
-- A stale confirmation, a resumed scheduler or an unexpected row count aborts the transaction.
SELECT EXISTS(SELECT FROM regent_landsraad.config
 WHERE singleton AND NOT live AND xmin::text=:'rev') AS verified \gset
\if :verified
\else
DO $$ BEGIN RAISE EXCEPTION 'The paused settings have changed'; END $$;
\endif
\endif
\if :remove
DROP FUNCTION regent_landsraad.apply_turn(bigint);
DROP VIEW regent_landsraad.preview;
ALTER SCHEMA regent_landsraad RENAME TO regent_archive;
COMMENT ON SCHEMA regent_archive IS 'Regent retained data v1';
\else
COMMENT ON SCHEMA regent_landsraad IS 'Regent schema v1';
ALTER TABLE regent_landsraad.config ALTER COLUMN side SET DEFAULT 'Both', ALTER COLUMN pct SET DEFAULT 8;
CREATE OR REPLACE VIEW regent_landsraad.preview AS
WITH settings AS (SELECT * FROM regent_landsraad.config
), population AS (
  SELECT sum(greatest(connected_players,0)) FILTER (WHERE connected_players IS NOT NULL) AS players
  FROM dune.farm_state WHERE alive AND ready
), cfg AS (
  SELECT s.*, p.players,
    floor(extract(epoch FROM now())/(60.0*nullif(minutes,0))) AS slot,
    CASE difficulty WHEN 'Easy' THEN 0.5 WHEN 'Normal' THEN 1 WHEN 'Hard' THEN 2 END AS factor
  FROM settings s CROSS JOIN population p
), bots AS (
  SELECT f.id, f.name, s.*, coalesce(CASE f.name WHEN 'Atreides' THEN s.atreides_pct ELSE s.harkonnen_pct END,s.pct) AS effective_pct
  FROM dune.factions f CROSS JOIN cfg s
  WHERE f.name IN ('Atreides','Harkonnen') AND s.side IN ('Both',f.name)
), active AS (
  SELECT d.term_id FROM dune.landsraad_decree_term d
  WHERE d.start_time <= now() AND now() < d.end_time
    AND d.winning_faction_id IS NULL
), board AS (
  SELECT t.* FROM dune.landsraad_tasks t JOIN active a USING(term_id)
  WHERE (SELECT count(*) FROM active)=1
), valid AS (
  SELECT term_id FROM board GROUP BY term_id
  HAVING count(*)=25 AND count(DISTINCT board_index)=25
     AND min(board_index)=0 AND max(board_index)=24
     AND count(*) FILTER (WHERE sysselraad)=0 AND count(*) FILTER (WHERE goal_amount>0)=25
), cells AS (
  SELECT b.id AS bot, b.name, b.pct, t.term_id, t.id AS task,
         t.board_index AS pos, t.house_name, t.goal_amount AS goal,
         t.winning_faction_id AS winner, t.completed,
         coalesce(c.amount,0) AS points,
         EXISTS (SELECT 1 FROM dune.landsraad_task_reveal_state r
                 WHERE r.task_id=t.id AND r.faction_id=b.id AND r.revealed) AS visible
  FROM bots b CROSS JOIN (board t JOIN valid v USING(term_id))
  LEFT JOIN dune.landsraad_task_faction_contributions c
    ON c.task_id=t.id AND c.faction_id=b.id
), lines AS (
  -- Count claimed cells across the entire board. Only visible targets may be selected.
  SELECT c.*, l.path,
    count(*) FILTER (WHERE winner=bot) OVER w AS ours,
    count(*) FILTER (WHERE winner<>bot) OVER w AS theirs
  FROM cells c CROSS JOIN LATERAL (VALUES
    ('row ' || (pos/5+1)), ('column ' || (pos%5+1)),
    (CASE WHEN pos IN (0,6,12,18,24) THEN 'main diagonal' END),
    (CASE WHEN pos IN (4,8,12,16,20) THEN 'other diagonal' END)
  ) l(path)
  WHERE l.path IS NOT NULL
  WINDOW w AS (PARTITION BY bot,path)
), choices AS (
  SELECT l.*, b.allow_win,b.targets,b.slot,b.strategic,
    bool_or(ours=4) OVER w AS winning,
    count(*) FILTER (WHERE theirs=0) OVER w AS open_lines,
    CASE WHEN ours=4 THEN 5 WHEN b.defensive AND theirs=4 THEN 4
         WHEN NOT b.strategic THEN 0
         WHEN theirs=0 AND ours>0 THEN 3 WHEN theirs=0 THEN 2 ELSE 1 END AS priority
  FROM lines l JOIN bots b ON l.bot=b.id
  WHERE visible AND NOT completed AND winner IS NULL AND goal>0
    AND points>=0 AND points<goal
  WINDOW w AS (PARTITION BY bot,task)
), houses AS (
  SELECT DISTINCT ON (bot,task) *
  FROM choices WHERE allow_win OR NOT winning
  ORDER BY bot,task,priority DESC,ours DESC,path
), ranked AS (
  SELECT *, row_number() OVER (PARTITION BY bot ORDER BY priority DESC,
    CASE WHEN NOT strategic THEN md5(concat_ws('/',slot,bot,task)) END,
    CASE WHEN theirs=0 THEN ours ELSE 0 END DESC,
    open_lines DESC,points::numeric/goal DESC,pos) AS pick
  FROM houses
), shortlist AS (
  SELECT *, CASE pick WHEN 1 THEN 6 WHEN 2 THEN 3 ELSE 1 END AS weight
  FROM ranked WHERE pick<=targets
), split AS (
  SELECT *, weight::numeric/sum(weight) OVER (PARTITION BY bot) AS share
  FROM shortlist
), dice AS (
  SELECT b.*,v.term_id,
    decode(md5(concat_ws('/',v.term_id,b.id,b.slot)),'hex') AS rolls
  FROM bots b LEFT JOIN valid v ON true
), turns AS (
  SELECT d.*,
    CASE WHEN factor IS NULL OR pct<=0 OR pct>100 OR minutes NOT BETWEEN 1 AND 1440
           OR variance NOT BETWEEN 0 AND 100 OR targets NOT BETWEEN 1 AND 3 THEN 'Invalid settings'
         WHEN term_id IS NULL THEN 'No valid active board'
         WHEN players IS NULL AND (pause_empty OR scale_players) THEN 'Population unknown'
         WHEN pause_empty AND players=0 THEN 'Paused'
         WHEN activity AND get_byte(rolls,0)<51 THEN 'Idle'
         WHEN activity AND get_byte(rolls,0)>=230 THEN 'Burst'
         ELSE 'Regular' END AS mode,
    effective_pct*factor*(1+(get_byte(rolls,1)*2-255)*variance/25500.0)*
      CASE WHEN scale_players THEN least(2,1+greatest(players-1,0)*0.25) ELSE 1 END AS rate
  FROM dice d
), plan AS (
  SELECT t.name AS faction,t.term_id,t.players,t.mode,t.slot,t.minutes,
    r.pick,r.house_name,r.task,r.points,r.goal,r.priority,r.path,r.open_lines,r.winning,
    CASE WHEN r.task IS NULL OR t.mode NOT IN ('Regular','Burst') THEN 0
         ELSE least(r.goal-r.points,round(r.goal*t.rate*r.share*
                 CASE WHEN t.mode='Burst' THEN 3 ELSE 1 END/100)) END AS delta
  FROM turns t LEFT JOIN split r ON r.bot=t.id
)
SELECT faction,term_id,players,
  to_timestamp((slot*minutes*60)::double precision) AT TIME ZONE 'UTC' AS turn_utc,
  mode,pick,replace(house_name,'DA_House','') AS house,task AS task_id,
  CASE WHEN task IS NULL THEN 'No eligible target'
       WHEN priority=5 THEN 'Complete ' || path
       WHEN priority=4 THEN 'Block ' || path
       WHEN priority=3 THEN 'Extend ' || path
       WHEN priority=2 THEN 'Start a line (' || open_lines || ' open lines)'
       WHEN priority=0 THEN 'Shuffled target'
       ELSE 'Contest remaining territory' END AS reason,
  points AS current_points,delta AS proposed_add,points+delta AS projected,goal,
  coalesce(points+delta=goal,false) AS would_capture,
  coalesce(winning AND points+delta=goal,false) AS would_win
FROM plan ORDER BY faction,pick;
CREATE OR REPLACE FUNCTION regent_landsraad.apply_turn(expected_term bigint)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER
SET search_path = pg_catalog,dune,pg_temp AS $body$
DECLARE
 cfg regent_landsraad.config%ROWTYPE;
 m record;
 fid dune.factions.id%TYPE;
 actual bigint;
 stamp timestamp;
 result jsonb := '[]'::jsonb;
 total bigint := 0;
 won bigint;
BEGIN
 SELECT * INTO STRICT cfg FROM regent_landsraad.config FOR UPDATE NOWAIT;
 IF NOT cfg.enabled OR NOT cfg.live THEN
   RAISE EXCEPTION 'Disabled or simulation only';
 END IF;
 stamp := to_timestamp((floor(extract(epoch FROM now())/(60*cfg.minutes))*60*cfg.minutes)::double precision) AT TIME ZONE 'UTC';
 IF EXISTS(SELECT FROM regent_landsraad.history h WHERE h.term_id=expected_term
            AND (h.turn_utc=stamp OR h.applied_at AT TIME ZONE 'UTC'>=stamp)) THEN
   RAISE EXCEPTION 'Turn already applied';
 END IF;
 PERFORM 1 FROM dune.landsraad_decree_term WHERE term_id=expected_term
   AND start_time<=now() AND clock_timestamp()<end_time AND winning_faction_id IS NULL FOR UPDATE NOWAIT;
 IF NOT FOUND THEN RAISE EXCEPTION 'Term changed or closed'; END IF;
 PERFORM 1 FROM dune.landsraad_tasks WHERE term_id=expected_term ORDER BY id FOR UPDATE NOWAIT;
 IF (SELECT count(*) FROM regent_landsraad.preview WHERE term_id=expected_term)=0 THEN
   RAISE EXCEPTION 'No valid active board';
 END IF;
 FOR m IN SELECT * FROM regent_landsraad.preview WHERE proposed_add>0
   ORDER BY pick, CASE WHEN mod(extract(epoch FROM stamp)/(60*cfg.minutes),2)=0
     THEN faction END ASC, faction DESC
 LOOP
   IF m.term_id IS DISTINCT FROM expected_term OR m.turn_utc IS DISTINCT FROM stamp THEN
     RAISE EXCEPTION 'Board mismatch';
   END IF;
   SELECT id INTO STRICT fid FROM dune.factions WHERE name=m.faction;
   -- An earlier pick from the other side may have claimed this task.
   IF NOT EXISTS(SELECT FROM dune.landsraad_tasks WHERE id=m.task_id AND term_id=expected_term
     AND NOT completed AND winning_faction_id IS NULL AND goal_amount=m.goal) THEN CONTINUE; END IF;
   PERFORM 1 FROM dune.landsraad_task_reveal_state WHERE task_id=m.task_id
     AND faction_id=fid AND revealed FOR SHARE NOWAIT;
   IF NOT FOUND THEN RAISE EXCEPTION 'Reveal changed'; END IF;
   SELECT amount INTO actual FROM dune.landsraad_task_faction_contributions
     WHERE task_id=m.task_id AND faction_id=fid FOR UPDATE NOWAIT;
   IF coalesce(actual,0)<>m.current_points THEN RAISE EXCEPTION 'Score changed since preview'; END IF;
   INSERT INTO dune.landsraad_task_faction_contributions AS c(task_id,faction_id,amount)
   VALUES(m.task_id,fid,m.projected)
   ON CONFLICT(faction_id,task_id) DO UPDATE SET amount=c.amount+m.proposed_add
     WHERE c.amount=m.current_points
   RETURNING amount INTO actual;
   IF NOT FOUND OR actual IS DISTINCT FROM m.projected THEN RAISE EXCEPTION 'Score changed'; END IF;
   IF m.would_capture AND NOT EXISTS(SELECT FROM dune.landsraad_tasks
     WHERE id=m.task_id AND completed AND winning_faction_id=fid) THEN
     RAISE EXCEPTION 'Capture trigger failed';
   END IF;
   result := result || jsonb_build_array(to_jsonb(m));
   total := total+m.proposed_add;
   SELECT winning_faction_id INTO won FROM dune.landsraad_decree_term WHERE term_id=expected_term;
   IF won IS NOT NULL THEN
     IF NOT cfg.allow_win THEN RAISE EXCEPTION 'Term win prohibited'; END IF;
     EXIT;
   END IF;
 END LOOP;
 IF total=0 THEN RETURN jsonb_build_object('status','No active moves','points',0); END IF;
 IF NOT EXISTS(SELECT FROM dune.landsraad_decree_term WHERE term_id=expected_term AND clock_timestamp()<end_time)
   OR clock_timestamp() AT TIME ZONE 'UTC'>=stamp+cfg.minutes*interval '1 minute' THEN
   RAISE EXCEPTION 'Term or slot ended during execution';
 END IF;
 INSERT INTO regent_landsraad.history(term_id,turn_utc,pilot,settings,moves)
   VALUES(expected_term,stamp,false,to_jsonb(cfg),result);
 PERFORM pg_notify('landsraad_notify_channel','progress_updated#{"changed":true}');
 RETURN jsonb_build_object('points',total,'moves',result,'winner',won);
END $body$;
REVOKE ALL ON FUNCTION regent_landsraad.apply_turn(bigint) FROM PUBLIC;
-- Validate all dependencies at install time without scoring.
SELECT count(*) AS checked FROM regent_landsraad.preview \gset
DO $check$
BEGIN
 IF (SELECT count(DISTINCT name) FROM dune.factions WHERE name IN ('Atreides','Harkonnen')) <> 2 THEN
   RAISE EXCEPTION 'Faction data unavailable';
 END IF;
 IF (SELECT count(DISTINCT tgrelid) FROM pg_trigger
     WHERE tgrelid IN ('dune.landsraad_tasks'::regclass,'dune.landsraad_task_faction_contributions'::regclass)
       AND NOT tgisinternal AND tgenabled IN ('O','A')) <> 2 THEN
   RAISE EXCEPTION 'Missing game triggers';
 END IF;
END $check$;
\endif
COMMIT;
