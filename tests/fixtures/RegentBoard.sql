BEGIN;
CREATE SCHEMA dune;
CREATE TABLE dune.farm_state(map text, alive boolean, ready boolean, connected_players int);
INSERT INTO dune.farm_state VALUES ('Survival_1',true,true,1);
CREATE TABLE dune.factions(id bigint PRIMARY KEY, name text);
INSERT INTO dune.factions VALUES (1,'Atreides'),(2,'Harkonnen');
CREATE TABLE dune.landsraad_decree_term(term_id bigint PRIMARY KEY, start_time timestamptz, end_time timestamptz, winning_faction_id bigint);
INSERT INTO dune.landsraad_decree_term VALUES (1,now()-interval '1 day',now()+interval '1 day',NULL);
CREATE TABLE dune.landsraad_tasks(id bigint PRIMARY KEY, term_id bigint, board_index int, goal_amount int,
    house_name text, completed boolean DEFAULT false, winning_faction_id bigint, sysselraad boolean DEFAULT false);
INSERT INTO dune.landsraad_tasks(id,term_id,board_index,goal_amount,house_name)
SELECT i+1,1,i,5000,'House'||i FROM generate_series(0,24) i;
CREATE TABLE dune.landsraad_task_reveal_state(task_id bigint, faction_id bigint, revealed boolean);
INSERT INTO dune.landsraad_task_reveal_state SELECT t.id,f.id,true FROM dune.landsraad_tasks t CROSS JOIN dune.factions f;
CREATE TABLE dune.landsraad_task_faction_contributions(task_id bigint, faction_id bigint, amount bigint, PRIMARY KEY(faction_id,task_id));
-- Installation expects triggers on both tables. No capture is needed here.
CREATE FUNCTION dune.pass_row() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RETURN NEW; END $$;
CREATE TRIGGER task BEFORE UPDATE ON dune.landsraad_tasks FOR EACH ROW EXECUTE FUNCTION dune.pass_row();
CREATE TRIGGER contribution BEFORE INSERT ON dune.landsraad_task_faction_contributions FOR EACH ROW EXECUTE FUNCTION dune.pass_row();

\set op install
@@SCHEMA@@
UPDATE regent_landsraad.config SET live=true, pause_empty=false;
CREATE TEMP VIEW dst_preview AS
@@PREVIEW@@;

DO $$
DECLARE
    n int;
    bad int;
BEGIN
    -- Find a non-idle control turn, independent of the CI runner's clock.
    FOR n IN 1..100 LOOP
        UPDATE dune.landsraad_decree_term SET term_id=n;
        UPDATE dune.landsraad_tasks SET term_id=n;
        EXIT WHEN EXISTS (SELECT FROM dst_preview WHERE proposed_add>0);
    END LOOP;
    IF NOT EXISTS (SELECT FROM dst_preview WHERE proposed_add>0) THEN
        RAISE EXCEPTION 'No positive control turn';
    END IF;
    IF EXISTS (SELECT faction,mode,pick,house,proposed_add FROM dst_preview
               EXCEPT ALL SELECT faction,mode,pick,house,proposed_add FROM regent_landsraad.preview)
       OR (SELECT count(*) FROM dst_preview) <> (SELECT count(*) FROM regent_landsraad.preview) THEN
        RAISE EXCEPTION 'Valid board plans differ';
    END IF;

    FOREACH bad IN ARRAY ARRAY[0,-1,NULL] LOOP
        UPDATE dune.landsraad_tasks SET goal_amount=bad WHERE board_index=24;
        IF (SELECT count(*) FROM dst_preview WHERE mode='No valid active board' AND proposed_add=0) <> 2
           OR (SELECT count(*) FROM regent_landsraad.preview WHERE mode='No valid active board' AND proposed_add=0) <> 2 THEN
            RAISE EXCEPTION 'Invalid goal %, DST proposed %, Regent proposed %', bad,
                (SELECT sum(proposed_add) FROM dst_preview), (SELECT sum(proposed_add) FROM regent_landsraad.preview);
        END IF;
    END LOOP;
    UPDATE dune.landsraad_tasks SET goal_amount=0 WHERE board_index=24;
END $$;

@@TICK@@
DO $$
BEGIN
    IF EXISTS (SELECT FROM dune.landsraad_task_faction_contributions) OR EXISTS (SELECT FROM regent_landsraad.history) THEN
        RAISE EXCEPTION 'Invalid board produced a write';
    END IF;
END $$;
-- Also cover malformed layouts and recovery without reinstalling the view.
CREATE FUNCTION pg_temp.check_board(expected boolean) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF (SELECT bool_and(term_id IS NOT NULL) FROM dst_preview) IS DISTINCT FROM expected
       OR (SELECT bool_and(term_id IS NOT NULL) FROM regent_landsraad.preview) IS DISTINCT FROM expected THEN
        RAISE EXCEPTION 'Unexpected board validity, expected %', expected;
    END IF;
END $$;
UPDATE dune.landsraad_tasks SET goal_amount=6000 WHERE board_index=24;
SELECT pg_temp.check_board(true);
UPDATE dune.landsraad_tasks SET board_index=23 WHERE board_index=24;
SELECT pg_temp.check_board(false);
DELETE FROM dune.landsraad_tasks WHERE id=25;
SELECT pg_temp.check_board(false);
SELECT 'board checks passed';
ROLLBACK;
