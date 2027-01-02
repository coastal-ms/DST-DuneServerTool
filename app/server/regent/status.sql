SELECT c.xmin::text,c.live::int,jsonb_build_object(
  'revision',c.xmin::text,'side',c.side,'atreides_pct',coalesce(c.atreides_pct,c.pct),'harkonnen_pct',coalesce(c.harkonnen_pct,c.pct),
  'pause_empty',c.pause_empty,'minutes',c.minutes,'allow_win',c.allow_win,
  'live',c.live,'enabled',c.enabled,
  'board',CASE
    WHEN EXISTS (SELECT FROM regent_landsraad.preview WHERE term_id IS NOT NULL) THEN 'active'
    WHEN NOT EXISTS (SELECT FROM dune.landsraad_decree_term WHERE start_time<=now() AND now()<end_time) THEN 'between'
    WHEN NOT EXISTS (SELECT FROM dune.landsraad_decree_term WHERE start_time<=now() AND now()<end_time
                     AND winning_faction_id IS NULL) THEN 'won'
    ELSE 'invalid' END,
  'ready',EXISTS (SELECT FROM dune.farm_state WHERE alive AND ready AND map='Survival_1')
          AND NOT EXISTS (SELECT FROM dune.farm_state WHERE alive AND ready AND connected_players IS NULL),
  'history',COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
      'term',h.term_id,'at',floor(extract(epoch FROM h.applied_at)*1000),
      'a',COALESCE(t.a,0),'h',COALESCE(t.h,0),'captures',t.captures
    ) ORDER BY h.applied_at DESC)
    FROM (SELECT term_id,applied_at,moves FROM regent_landsraad.history ORDER BY applied_at DESC LIMIT 12) h
    CROSS JOIN LATERAL (
      SELECT sum((m->>'proposed_add')::bigint) FILTER (WHERE m->>'faction'='Atreides') AS a,
             sum((m->>'proposed_add')::bigint) FILTER (WHERE m->>'faction'='Harkonnen') AS h,
             string_agg(m->>'house',', ') FILTER (WHERE (m->>'would_capture')::boolean) AS captures
      FROM jsonb_array_elements(h.moves) m
    ) t
  ),'[]'::jsonb)
) AS snapshot
FROM regent_landsraad.config c WHERE singleton AND difficulty='Normal' AND NOT scale_players
  AND targets=3 AND strategic AND defensive AND activity AND variance=25
  AND coalesce(atreides_pct,pct) IN (2,4,8,12,20) AND coalesce(harkonnen_pct,pct) IN (2,4,8,12,20)
  AND EXISTS (SELECT FROM pg_constraint WHERE conrelid='regent_landsraad.config'::regclass
              AND conname='regent_rates')
;
