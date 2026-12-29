BEGIN __DST_TRANSACTION__;
SET LOCAL statement_timeout = '12s';
SET LOCAL lock_timeout = '3s';
SET LOCAL search_path = pg_catalog, dune;

DO $dst$
DECLARE
    action constant text := '__DST_ACTION__';
    list_oid oid := to_regprocedure('dune.base_backup_get_available_backups(bigint)');
    data_oid oid := to_regprocedure('dune.base_backup_get_data(bigint)');
    list_anchor constant text := ', a.map)::availablebasebackup';
    data_anchor constant text := '(select map from actors where id = (totem_data).totem_actor_id)';
    list_sql text;
    data_sql text;
    supported boolean;
    enabled boolean;
    applied boolean := false;
    changed boolean := false;
    function_row record;
    anchor text;
    replacement text;
    -- Match the actors to the region's actual dimension-zero world partition.
    -- Stock configuration still controls tool availability and cooldown.
    eligible constant text := $conditions$
        %1$I.state = 'BaseBackup'
        AND %1$I.dimension_index = 0 AND destination.dimension_index = 0
        AND %1$I.partition_id <> destination.partition_id
        AND EXISTS (
            SELECT FROM dune.world_partition AS p
            WHERE p.dimension_index = 0 AND p.partition_id = %1$I.partition_id
              AND (p.map, %1$I.map) IN (
                  ('Survival_1', 'HaggaBasin'), ('DeepDesert_1', 'DeepDesert'), ('PolarCap_1', 'PolarCap_1')
              )
        )
        AND EXISTS (
            SELECT FROM dune.world_partition AS p
            WHERE p.dimension_index = 0 AND p.partition_id = destination.partition_id
              AND (p.map, destination.map) IN (
                  ('Survival_1', 'HaggaBasin'), ('DeepDesert_1', 'DeepDesert'), ('PolarCap_1', 'PolarCap_1')
              )
        )
    $conditions$;
BEGIN
    IF action NOT IN ('status', 'enable', 'disable') THEN
        RAISE EXCEPTION 'Invalid cross-map restoration action.';
    END IF;
    IF action <> 'status' AND NOT pg_try_advisory_xact_lock(177154, 17006) THEN
        RAISE EXCEPTION 'Another cross-map restoration change is in progress.';
    END IF;

    enabled := to_regclass('dune.dst_cross_map_restore') IS NOT NULL;
    IF enabled THEN
        SELECT count(*) = 2 AND coalesce(bool_and((
            function_oid IN (list_oid, data_oid)
            AND pg_get_functiondef(function_oid) = applied_sql
        ) IS TRUE), false)
        INTO applied
        FROM dune.dst_cross_map_restore;
    END IF;

    IF list_oid IS NOT NULL AND data_oid IS NOT NULL THEN
        list_sql := pg_get_functiondef(list_oid);
        data_sql := pg_get_functiondef(data_oid);
    END IF;
    SELECT coalesce(
        list_sql IS NOT NULL AND data_sql IS NOT NULL
        AND (SELECT count(*) = 2 FROM pg_proc AS p JOIN pg_language AS l ON l.oid = p.prolang
             WHERE p.proowner = current_user::regrole AND NOT p.prosecdef
               AND ((p.oid = list_oid AND l.lanname = 'sql')
                 OR (p.oid = data_oid AND l.lanname = 'plpgsql')))
        AND (applied OR (
            cardinality(string_to_array(list_sql, list_anchor)) = 2
            AND cardinality(string_to_array(data_sql, data_anchor)) = 2
            AND strpos(list_sql, 'bb.player_id = base_backup_get_available_backups.in_player_id') > 0
            AND strpos(data_sql, 'in_base_backup_id bigint') > 0
        )), false)
        AND to_regclass('dune.bbt_regions_v1') IS NULL
        AND to_regclass('dune.edrilia_test11_rollback') IS NULL
        AND to_regclass('dune.edrilia_crossmap_rollback') IS NULL
    INTO supported;

    IF action <> 'status' AND action <> (CASE WHEN enabled THEN 'enable' ELSE 'disable' END) THEN
        IF enabled AND NOT applied THEN
            RAISE EXCEPTION 'The game database changed after cross-map restoration was enabled. Review the existing definitions before replacing them.';
        END IF;
        IF action = 'enable' AND NOT supported THEN
            RAISE EXCEPTION 'The base backup functions differ from the supported definitions or already have another patch.';
        END IF;
        IF EXISTS (SELECT FROM dune.player_state WHERE online_status::text IS DISTINCT FROM 'Offline') THEN
            RAISE EXCEPTION 'All players must log out before changing cross-map base restoration.';
        END IF;

        IF action = 'enable' THEN
            CREATE TABLE dune.dst_cross_map_restore (
                function_oid oid PRIMARY KEY,
                original_sql text NOT NULL,
                applied_sql text NOT NULL
            );
            REVOKE ALL ON dune.dst_cross_map_restore FROM PUBLIC;

            FOR function_row IN
                SELECT * FROM (VALUES (list_oid, list_sql), (data_oid, data_sql)) AS functions(oid, definition)
            LOOP
                IF function_row.oid = list_oid THEN
                    anchor := list_anchor;
                    replacement := format($list$, COALESCE((
                        SELECT destination.map FROM dune.actors AS destination
                        WHERE destination.id = bb.player_id AND %s
                    ), a.map))::availablebasebackup$list$, format(eligible, 'a'));
                ELSE
                    anchor := data_anchor;
                    replacement := format($data$(SELECT COALESCE((
                        SELECT destination.map
                        FROM dune.base_backups AS saved_backup
                        JOIN dune.actors AS destination ON destination.id = saved_backup.player_id
                        WHERE saved_backup.id = in_base_backup_id AND %s
                    ), source.map) FROM dune.actors AS source
                    WHERE source.id = (totem_data).totem_actor_id)$data$, format(eligible, 'source'));
                END IF;
                IF pg_get_functiondef(function_row.oid) IS DISTINCT FROM function_row.definition THEN
                    RAISE EXCEPTION 'A backup lookup changed during setup.';
                END IF;
                EXECUTE replace(function_row.definition, anchor, replacement);
                INSERT INTO dune.dst_cross_map_restore
                VALUES (function_row.oid, function_row.definition, pg_get_functiondef(function_row.oid));
            END LOOP;
        ELSE
            FOR function_row IN SELECT * FROM dune.dst_cross_map_restore ORDER BY function_oid LOOP
                IF pg_get_functiondef(function_row.function_oid) IS DISTINCT FROM function_row.applied_sql THEN
                    RAISE EXCEPTION 'A backup lookup changed during rollback.';
                END IF;
                EXECUTE function_row.original_sql;
                IF pg_get_functiondef(function_row.function_oid) IS DISTINCT FROM function_row.original_sql THEN
                    RAISE EXCEPTION 'Could not verify the restored backup lookup.';
                END IF;
            END LOOP;
            DROP TABLE dune.dst_cross_map_restore;
        END IF;
        enabled := action = 'enable';
        applied := enabled;
        changed := true;
    END IF;

    PERFORM set_config('dst.cross_map_result', json_build_object(
        'ok', true, 'available', true, 'enabled', enabled, 'applied', applied,
        'supported', supported, 'changed', changed
    )::text, true);
END
$dst$;
SELECT current_setting('dst.cross_map_result');
COMMIT;
