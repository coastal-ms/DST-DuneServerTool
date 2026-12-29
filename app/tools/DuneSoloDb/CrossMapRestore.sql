CREATE TABLE dst_solo_backup_original_map (
    actor_id INTEGER PRIMARY KEY,
    original_map TEXT NOT NULL,
    projected_map TEXT NOT NULL
) STRICT;

CREATE TABLE dst_solo_backup_allowed_map (map TEXT PRIMARY KEY) STRICT;
INSERT INTO dst_solo_backup_allowed_map VALUES ('HaggaBasin'), ('DeepDesert'), ('PolarCap_1');

CREATE VIEW dst_solo_backup_candidates AS
SELECT DISTINCT stored.id AS actor_id, stored.map AS current_map,
       CASE WHEN original.projected_map = stored.map THEN original.original_map ELSE stored.map END AS original_map,
       CASE WHEN pawn.dimension_index = 0 AND allowed.map IS NOT NULL THEN pawn.map
            WHEN original.projected_map = stored.map THEN original.original_map
            ELSE stored.map END AS destination
FROM base_backup_linked_actors AS link
JOIN base_backups AS backup ON backup.id = link.id
JOIN totems AS totem ON totem.id = link.actor_id
JOIN actors AS stored ON stored.id = totem.id
JOIN player_state AS player ON player.player_pawn_id = backup.player_id
JOIN actors AS pawn ON pawn.id = player.player_pawn_id
LEFT JOIN dst_solo_backup_original_map AS original ON original.actor_id = stored.id
LEFT JOIN dst_solo_backup_allowed_map AS allowed ON allowed.map = pawn.map
WHERE stored.state > 0 AND stored.dimension_index = 0
  AND stored.map IN ('HaggaBasin', 'DeepDesert', 'PolarCap_1');

CREATE VIEW dst_solo_backup_refresh AS SELECT 1 AS run;
CREATE TRIGGER dst_solo_backup_refresh_apply INSTEAD OF INSERT ON dst_solo_backup_refresh BEGIN
    DELETE FROM dst_solo_backup_original_map
    WHERE NOT EXISTS (
        SELECT 1 FROM base_backup_linked_actors AS linked
        JOIN actors AS a ON a.id = linked.actor_id
        WHERE linked.actor_id = dst_solo_backup_original_map.actor_id AND a.state > 0
    );
    INSERT INTO dst_solo_backup_original_map
        SELECT actor_id, original_map, destination FROM dst_solo_backup_candidates
        WHERE current_map <> destination
        ON CONFLICT(actor_id) DO UPDATE SET
            original_map = excluded.original_map, projected_map = excluded.projected_map;
    UPDATE actors
    SET map = (SELECT source.projected_map FROM dst_solo_backup_original_map AS source WHERE source.actor_id = actors.id)
    WHERE state > 0 AND dimension_index = 0
      AND id IN (SELECT source.actor_id FROM dst_solo_backup_original_map AS source WHERE source.projected_map <> actors.map);
END;

CREATE TRIGGER dst_solo_backup_pawn_update AFTER UPDATE OF map, dimension_index ON actors
WHEN (NEW.map IS NOT OLD.map OR NEW.dimension_index IS NOT OLD.dimension_index)
     AND EXISTS (SELECT 1 FROM player_state WHERE player_pawn_id = NEW.id)
BEGIN INSERT INTO dst_solo_backup_refresh VALUES (1); END;
CREATE TRIGGER dst_solo_backup_pawn_insert AFTER INSERT ON actors
WHEN EXISTS (SELECT 1 FROM player_state WHERE player_pawn_id = NEW.id)
BEGIN INSERT INTO dst_solo_backup_refresh VALUES (1); END;
CREATE TRIGGER dst_solo_backup_player_update AFTER UPDATE OF player_pawn_id ON player_state
WHEN NEW.player_pawn_id IS NOT OLD.player_pawn_id
BEGIN INSERT INTO dst_solo_backup_refresh VALUES (1); END;
CREATE TRIGGER dst_solo_backup_new_link AFTER INSERT ON base_backup_linked_actors
WHEN EXISTS (SELECT 1 FROM totems WHERE id = NEW.actor_id)
BEGIN INSERT INTO dst_solo_backup_refresh VALUES (1); END;
CREATE TRIGGER dst_solo_backup_new_totem AFTER INSERT ON totems
WHEN EXISTS (SELECT 1 FROM base_backup_linked_actors WHERE actor_id = NEW.id)
BEGIN INSERT INTO dst_solo_backup_refresh VALUES (1); END;
CREATE TRIGGER dst_solo_backup_actor_stored AFTER UPDATE OF state ON actors
WHEN NEW.state > 0 AND NEW.state IS NOT OLD.state
 AND EXISTS (SELECT 1 FROM base_backup_linked_actors WHERE actor_id = NEW.id)
BEGIN INSERT INTO dst_solo_backup_refresh VALUES (1); END;
CREATE TRIGGER dst_solo_backup_owner_update AFTER UPDATE OF player_id ON base_backups
WHEN NEW.player_id IS NOT OLD.player_id
BEGIN INSERT INTO dst_solo_backup_refresh VALUES (1); END;
CREATE TRIGGER dst_solo_backup_link_removed AFTER DELETE ON base_backup_linked_actors
WHEN NOT EXISTS (SELECT 1 FROM base_backup_linked_actors WHERE actor_id = OLD.actor_id)
BEGIN
    UPDATE actors SET map = (SELECT original_map FROM dst_solo_backup_original_map WHERE actor_id = OLD.actor_id)
    WHERE id = OLD.actor_id AND state > 0 AND dimension_index = 0
      AND map = (SELECT projected_map FROM dst_solo_backup_original_map WHERE actor_id = OLD.actor_id);
    DELETE FROM dst_solo_backup_original_map WHERE actor_id = OLD.actor_id;
END;

INSERT INTO dst_solo_backup_refresh VALUES (1);
