-- profile
INSERT INTO profile VALUES(1,?,?,1,?,1,CAST(? AS BLOB),'disarmed');
-- scope
INSERT INTO scope VALUES(?,1,'enabled');
-- binding
INSERT INTO binding VALUES(?,?,?,?,1,?,1);
-- stream
INSERT INTO stream(scope,source,id) VALUES(?,?,?);
-- boot
UPDATE profile SET gate_epoch=gate_epoch+1, mode='disarmed'
WHERE singleton=1 AND profile_id=? AND store_id=? AND guard_token=?
AND config_rev=? AND config_digest=CAST(? AS BLOB) AND mode IN ('ready','disarmed')
RETURNING gate_epoch;
-- mode
UPDATE profile SET mode=? WHERE singleton=1 AND gate_epoch=? AND mode IN ('disarmed','ready');
-- fence
SELECT s.writer_generation,s.next_seq,s.checkpoint,s.retired_through
FROM stream s JOIN scope c ON c.id=s.scope
JOIN binding b ON b.scope=s.scope AND b.id=s.source CROSS JOIN profile p
WHERE s.scope=? AND s.source=? AND s.id=? AND c.state='enabled'
AND b.enabled=1 AND b.adapter=? AND b.locator_ref=? AND b.rules=?
AND b.policy_rev=? AND c.epoch=? AND p.store_id=? AND p.gate_epoch=? AND p.mode='ready';
-- saved_fence
SELECT s.writer_generation,s.next_seq,s.checkpoint,s.retired_through
FROM stream s JOIN scope c ON c.id=s.scope
JOIN binding b ON b.scope=s.scope AND b.id=s.source CROSS JOIN profile p
WHERE s.scope=? AND s.source=? AND s.id=? AND c.state='enabled'
AND b.enabled=1 AND b.adapter=? AND b.locator_ref=? AND b.rules=?
AND b.policy_rev=? AND c.epoch=? AND p.store_id=? AND p.gate_epoch=? AND p.mode='disarmed';
-- handoff
UPDATE stream SET writer_generation=writer_generation+1
WHERE scope=? AND source=? AND id=? AND writer_generation=?
AND EXISTS (SELECT 1 FROM profile WHERE gate_epoch=? AND store_id=?);
-- replay
SELECT end_seq,digest FROM batch_ack WHERE scope=? AND source=? AND stream=? AND first_seq=?;
-- replay_positions
SELECT r.seq,r.end_seq,r.state,r.artifact,d.seq,g.reason FROM receipt r
LEFT JOIN duplicate_position d ON d.scope=r.scope AND d.source=r.source AND d.stream=r.stream AND d.seq=r.seq
LEFT JOIN gap g ON g.scope=r.scope AND g.source=r.source AND g.stream=r.stream AND g.seq=r.seq
WHERE r.scope=? AND r.source=? AND r.stream=? AND r.seq BETWEEN ? AND ?
ORDER BY r.seq;
-- blocked
SELECT 1 FROM tombstone WHERE scope=? AND source=? AND native_key=CAST(? AS BLOB) AND native_rev=CAST(? AS BLOB)
UNION ALL SELECT 1 FROM origin_block WHERE scope=? AND binding=?
AND ((origin_domain=? AND occurrence_key IS NULL AND first_pos<=? AND last_pos>=?) OR (occurrence_key IS NOT NULL AND occurrence_key=CAST(? AS BLOB)) OR (from_us<? AND until_us>?)) LIMIT 1;
-- existing
SELECT id,digest FROM artifact WHERE scope=? AND source=? AND native_key=CAST(? AS BLOB) AND native_rev=CAST(? AS BLOB);
-- artifact
INSERT INTO artifact(scope,id,kind,version,origin,representation,occurred_us,recorded_us,source,native_key,native_rev,digest)
VALUES(?,?,?,?,'observed',?,?,?,?,CAST(? AS BLOB),CAST(? AS BLOB),CAST(? AS BLOB));
-- part
INSERT INTO part VALUES(?,?,?,?,?,CAST(? AS BLOB),CAST(? AS BLOB),?);
-- origin
INSERT INTO evidence_origin VALUES(?,?,?,?,?,?,CAST(? AS BLOB),?,?);
-- resource
INSERT INTO resource_member VALUES(?,?,?,'original',NULL);
-- receipt
INSERT INTO receipt VALUES(?,?,?,?,?,CAST(? AS BLOB),?,?);
-- gap
INSERT INTO gap VALUES(?,?,?,?,?,?,?,?);
-- duplicate
INSERT INTO duplicate_position VALUES(?,?,?,?);
-- ack
INSERT INTO batch_ack VALUES(?,?,?,?,?,CAST(? AS BLOB));
-- advance
UPDATE stream SET next_seq=?, checkpoint=CAST(? AS BLOB)
WHERE scope=? AND source=? AND id=? AND writer_generation=? AND next_seq=? AND checkpoint IS CAST(? AS BLOB);
-- mark
INSERT INTO tombstone SELECT scope,source,native_key,native_rev,'forgotten' FROM artifact
WHERE scope=? AND id=? ON CONFLICT DO UPDATE SET reason='forgotten';
-- clear_ack
UPDATE batch_ack AS a SET digest=NULL WHERE a.scope=? AND EXISTS
(SELECT 1 FROM receipt r WHERE r.scope=a.scope AND r.source=a.source AND r.stream=a.stream
AND r.seq BETWEEN a.first_seq AND a.end_seq AND r.artifact=?);
-- clear_duplicate
DELETE FROM duplicate_position AS d WHERE d.scope=? AND EXISTS
(SELECT 1 FROM receipt r WHERE r.scope=d.scope AND r.source=d.source AND r.stream=d.stream AND r.seq=d.seq AND r.artifact=?);
-- retire
UPDATE receipt SET state='retired',digest=NULL,artifact=NULL WHERE scope=? AND artifact=?;
-- purge
DELETE FROM artifact WHERE scope=? AND id=?;
-- history
SELECT a.id,a.occurred_us,a.recorded_us,p.bytes,p.digest FROM resource_member r
JOIN artifact a ON a.scope=r.scope AND a.id=r.artifact
JOIN part p ON p.scope=a.scope AND p.artifact=a.id AND p.key='text'
WHERE r.scope=?1 AND a.source=?3 AND ((r.resource_id=?2 AND a.kind='editor.change')
OR (?4='desktop.content' AND a.kind='desktop.text'))
ORDER BY a.occurred_us DESC,a.ord DESC LIMIT 8;
-- selection
SELECT config_rev,config_digest FROM profile WHERE singleton=1 AND profile_id=? AND store_id=? AND guard_token=?;
-- activate
UPDATE profile SET config_rev=config_rev+1,config_digest=CAST(? AS BLOB),gate_epoch=gate_epoch+1
WHERE singleton=1 AND profile_id=? AND store_id=? AND guard_token=? AND mode='disarmed'
AND config_rev=? AND config_digest=CAST(? AS BLOB) RETURNING config_rev;
-- command
INSERT INTO operation(id,kind,owner_key,digest,phase,result_ref,updated_us)
VALUES(?,'settings',CAST(? AS BLOB),CAST(? AS BLOB),'committed',?,?);
-- result
SELECT CASE WHEN kind='settings' AND owner_key=CAST(?2 AS BLOB)
AND digest=CAST(?3 AS BLOB) AND phase='committed' THEN result_ref END
FROM operation WHERE id=?1;
-- index_text
INSERT INTO search_fts(scope,artifact,part,body) VALUES(?,?,'text',?);
-- unindex
DELETE FROM search_fts WHERE scope=? AND artifact=?;
-- search
SELECT a.id,a.occurred_us,a.recorded_us,p.bytes,p.digest FROM search_fts f
JOIN artifact a ON a.scope=f.scope AND a.id=f.artifact
JOIN resource_member r ON r.scope=a.scope AND r.artifact=a.id AND r.relation='original'
JOIN part p ON p.scope=a.scope AND p.artifact=a.id AND p.key=f.part
WHERE search_fts MATCH ? AND a.scope=? AND r.resource_id=? AND a.source=?
AND a.kind='editor.change' AND f.part='text' AND p.fidelity='source_text'
ORDER BY a.occurred_us DESC,a.id DESC LIMIT 8;
-- want_extract
INSERT INTO stage_cursor(scope,stage,version,wanted,scanned)
SELECT scope,'extract','1',ord,0 FROM artifact WHERE scope=? AND id=?
ON CONFLICT(scope,stage,version) DO UPDATE SET wanted=max(stage_cursor.wanted,excluded.wanted);
-- scope_fence
SELECT c.epoch,p.config_rev FROM scope c CROSS JOIN profile p
WHERE c.id=? AND c.epoch=? AND c.state='enabled' AND p.store_id=? AND p.gate_epoch=?
AND p.config_rev=? AND p.mode='ready';
-- saved_scope_fence
SELECT c.epoch,p.config_rev FROM scope c CROSS JOIN profile p
WHERE c.id=? AND c.epoch=? AND c.state='enabled' AND p.store_id=? AND p.gate_epoch=?
AND p.config_rev=? AND p.mode='disarmed';
-- extract_cursor
SELECT wanted,scanned FROM stage_cursor WHERE scope=? AND stage='extract' AND version='1';
-- extract_scan
SELECT a.ord,a.id,a.kind,a.source,a.representation,a.occurred_us,a.recorded_us,r.resource_id
FROM artifact a JOIN resource_member r ON r.scope=a.scope AND r.artifact=a.id AND r.relation='original'
WHERE a.scope=? AND a.ord>? AND a.ord<=? AND a.origin='observed'
ORDER BY a.ord LIMIT 8;
-- extract_advance
UPDATE stage_cursor SET scanned=? WHERE scope=? AND stage='extract' AND version='1'
AND scanned=? AND wanted>=?;
-- derived_artifact
INSERT INTO artifact(scope,id,kind,version,origin,occurred_us,recorded_us,digest)
VALUES(?,?,?,1,?,?,?,CAST(? AS BLOB));
-- artifact_ord
SELECT ord FROM artifact WHERE scope=? AND id=?;
-- input_edge
INSERT INTO input(scope,consumer,original) VALUES(?,?,?);
-- unit_create
INSERT INTO interpretation_unit(scope,unit_ord,first_ord,last_ord,member_count,manifest,result,state,reason)
VALUES(?,?,?,?,?,?,NULL,?,?);
-- unit_member_create
INSERT INTO interpretation_member(scope,unit_ord,original_ord,original,state) VALUES(?,?,?,?,?);
-- unit_member_state
UPDATE interpretation_member SET state=? WHERE scope=? AND unit_ord=? AND original=? AND state='pending';
-- unit_member_rows
SELECT original_ord,original,state FROM interpretation_member WHERE scope=? AND unit_ord=? ORDER BY original_ord;
-- reset_members
UPDATE interpretation_member SET state='pending' WHERE scope=?1 AND unit_ord IN (SELECT unit_ord FROM interpretation_unit WHERE scope=?1 AND result=?2) AND state<>'excluded';
-- measured_head
INSERT INTO working_head(scope,measured,measured_through,revision) VALUES(?,?,?,1)
ON CONFLICT(scope) DO UPDATE SET measured=excluded.measured,measured_through=excluded.measured_through,
revision=working_head.revision+1 WHERE working_head.measured_through<excluded.measured_through;
-- artifact_part
SELECT p.bytes,p.digest,p.media,p.fidelity,p.extent FROM part p WHERE p.scope=? AND p.artifact=? AND p.key=?;
-- original_info
SELECT a.ord,a.id,a.kind,a.source,a.representation,a.occurred_us,a.recorded_us,r.resource_id
FROM artifact a JOIN resource_member r ON r.scope=a.scope AND r.artifact=a.id AND r.relation='original'
WHERE a.scope=? AND a.id=? AND a.origin='observed';
-- episode_candidates
SELECT a.ord,a.id,a.kind,a.source,a.representation,a.occurred_us,a.recorded_us,r.resource_id
FROM resource_member r JOIN artifact a ON a.scope=r.scope AND a.id=r.artifact
WHERE r.scope=? AND r.resource_id=? AND r.relation='original' AND a.origin='observed'
AND a.occurred_us>=? AND a.occurred_us<=? AND a.ord<=?
ORDER BY a.occurred_us DESC,a.ord DESC LIMIT 17;
-- episode_gaps
SELECT 1 FROM gap g WHERE g.scope=?1 AND g.source=?2 AND EXISTS(
 SELECT 1 FROM receipt prior JOIN receipt later
 ON later.scope=prior.scope AND later.source=prior.source AND later.stream=prior.stream
 WHERE prior.scope=g.scope AND prior.source=g.source AND prior.stream=g.stream
 AND prior.artifact=?5 AND later.artifact=?6 AND prior.seq<>later.seq
 AND prior.state='accepted' AND later.state='accepted'
 AND NOT EXISTS(SELECT 1 FROM duplicate_position d WHERE d.scope=prior.scope AND d.source=prior.source AND d.stream=prior.stream AND d.seq=prior.seq)
 AND NOT EXISTS(SELECT 1 FROM duplicate_position d WHERE d.scope=later.scope AND d.source=later.source AND d.stream=later.stream AND d.seq=later.seq) AND (
  (g.start_us IS NOT NULL AND g.end_us IS NOT NULL AND g.start_us<?3 AND g.end_us>?4)
  OR ((g.start_us IS NULL OR g.end_us IS NULL) AND min(prior.seq,later.seq)<g.seq AND max(prior.seq,later.seq)>g.seq))) LIMIT 1;
-- episode_versions
SELECT DISTINCT v.episode FROM episode_version v JOIN input i ON i.scope=v.scope AND i.consumer=v.artifact
WHERE v.scope=? AND i.original=? AND length(v.episode)=32 LIMIT 9;
-- episode_latest
SELECT v.artifact FROM episode_version v JOIN artifact a ON a.scope=v.scope AND a.id=v.artifact
WHERE v.scope=? AND v.episode=? ORDER BY a.ord DESC LIMIT 1;
-- episode_version
INSERT INTO episode_version(scope,episode,artifact) VALUES(?,?,?);
-- episode_resource
INSERT INTO resource_member(scope,resource_id,artifact,relation,basis) VALUES(?,?,?,'episode',NULL);
-- pending_unit
SELECT u.unit_ord,u.last_ord,u.manifest FROM interpretation_unit u
WHERE u.scope=?1 AND u.unit_ord=?2 AND u.state='pending' AND NOT EXISTS
(SELECT 1 FROM work w JOIN active_attempt t ON t.scope=w.scope AND t.work_id=w.id
 WHERE w.scope=u.scope AND w.manifest=u.manifest);
-- pending_units
SELECT unit_ord FROM interpretation_unit u WHERE u.scope=? AND u.state='pending' AND NOT EXISTS
(SELECT 1 FROM work w JOIN active_attempt t ON t.scope=w.scope AND t.work_id=w.id
 WHERE w.scope=u.scope AND w.manifest=u.manifest)
ORDER BY (u.reason='attempt_failed'),u.unit_ord LIMIT 16;
-- unit_inputs
SELECT original FROM input WHERE scope=? AND consumer=? ORDER BY original;
-- prepare_work
INSERT INTO work(scope,id,logical_key,kind,store_id,gate_epoch,scope_epoch,config_rev,manifest,state)
VALUES(?,?,?,'interpret',?,?,?,?,?,'queued')
ON CONFLICT(scope,logical_key) DO UPDATE SET gate_epoch=excluded.gate_epoch,config_rev=excluded.config_rev
WHERE work.state='queued' AND work.manifest=excluded.manifest
RETURNING id;
-- work_target
SELECT target FROM work WHERE scope=? AND id=?;
-- bind_work_target
UPDATE work SET target=? WHERE scope=? AND id=? AND target IS NULL AND state='queued';
-- start_attempt
INSERT INTO attempt(scope,id,work_id,state,started_us) VALUES(?,?,?,'prepared',?);
-- issue_attempt
UPDATE attempt SET state='issued' WHERE scope=? AND work_id=? AND id=? AND state='prepared';
-- provider_returned
UPDATE attempt SET outcome='provider_returned' WHERE scope=? AND work_id=? AND id=? AND state='issued' AND outcome IS NULL;
-- provider_uncertain
UPDATE attempt SET state='unknown',outcome='provider_uncertain',ended_us=? WHERE scope=? AND work_id=? AND id=? AND state='issued' AND outcome IS NULL;
-- unknown_attempts
SELECT count(*) FROM model_execution;
-- model_issue
INSERT INTO model_execution(singleton,operation,route,issued_us) VALUES(1,?,?,?);
-- model_return
DELETE FROM model_execution WHERE singleton=1 AND operation=? AND route=?;
-- attempt_prepared
SELECT 1 FROM attempt WHERE scope=? AND work_id=? AND id=? AND state='prepared' AND outcome IS NULL;
-- attempt_returned
SELECT 1 FROM attempt WHERE scope=? AND work_id=? AND id=? AND state='issued' AND outcome='provider_returned';
-- restore_loss_cover
SELECT 1 FROM receipt r JOIN gap g ON g.scope=r.scope AND g.source=r.source AND g.stream=r.stream AND g.seq=r.seq
WHERE r.scope=? AND r.source=? AND r.stream=? AND r.seq<=? AND r.end_seq>=? AND g.reason='restore_loss' LIMIT 1;
-- active_attempt
INSERT INTO active_attempt(scope,work_id,attempt_id) VALUES(?,?,?);
-- settle_fence
SELECT w.manifest,u.unit_ord,u.last_ord FROM work w JOIN active_attempt x ON x.scope=w.scope AND x.work_id=w.id
JOIN interpretation_unit u ON u.scope=w.scope AND u.manifest=w.manifest
JOIN attempt a ON a.scope=x.scope AND a.id=x.attempt_id AND a.work_id=w.id
WHERE w.scope=? AND w.id=? AND x.attempt_id=? AND w.store_id=? AND w.gate_epoch=?
AND w.scope_epoch=? AND w.config_rev=? AND w.state='queued' AND u.state='pending' AND (a.state='prepared' OR (a.state='issued' AND a.outcome='provider_returned'));
-- settle_attempt
UPDATE attempt SET state='completed',outcome=?1,ended_us=?2 WHERE scope=?3 AND work_id=?4 AND id=?5 AND ((state='prepared' AND ?1<>'accepted') OR (state='issued' AND outcome='provider_returned'));
-- clear_attempt
DELETE FROM active_attempt WHERE scope=? AND work_id=? AND attempt_id=?;
-- accept_work
UPDATE work SET state='accepted',result=? WHERE scope=? AND id=? AND state='queued';
-- settle_unit
UPDATE interpretation_unit SET state=?,reason=?,result=? WHERE scope=? AND unit_ord=? AND state='pending';
-- accept_head
UPDATE working_head SET interpreted=?,interpreted_through=?,revision=revision+1
WHERE scope=? AND interpreted_through<? AND measured_through>=?;
-- support_edge
INSERT INTO support(scope,consumer,claim,original,part,lo,hi) VALUES(?,?,?,?,?,?,?);
-- recover_scope_attempts
UPDATE attempt SET state='abandoned',outcome='interrupted',ended_us=? WHERE scope=? AND (state='prepared' OR (state='issued' AND outcome='provider_returned')) AND EXISTS(SELECT 1 FROM active_attempt x WHERE x.scope=attempt.scope AND x.work_id=attempt.work_id AND x.attempt_id=attempt.id);
-- recover_scope_active
DELETE FROM active_attempt WHERE scope=? AND EXISTS(SELECT 1 FROM attempt a WHERE a.scope=active_attempt.scope AND a.id=active_attempt.attempt_id AND a.state='abandoned');
-- boot_attempts
UPDATE attempt SET state=CASE WHEN state='prepared' OR outcome='provider_returned' THEN 'abandoned' ELSE 'unknown' END,outcome='interrupted',ended_us=? WHERE state IN ('prepared','issued');
-- boot_active
DELETE FROM active_attempt;
-- working_head
SELECT measured,interpreted,measured_through,interpreted_through,revision FROM working_head WHERE scope=?;
-- unit_counts
SELECT state,count(*),sum(member_count),
       sum(CASE WHEN state='pending' AND reason='attempt_failed' THEN member_count ELSE 0 END)
FROM interpretation_unit WHERE scope=? GROUP BY state;
-- collection_originals
WITH positions AS (
 SELECT DISTINCT scope,source,stream,artifact FROM receipt WHERE scope=?2 AND state='accepted'
)
SELECT p.source,p.stream,count(*),sum(CASE WHEN a.recorded_us>=?1 THEN 1 ELSE 0 END),
       max(a.recorded_us),max(a.occurred_us),sum(r.bytes)
FROM positions p JOIN artifact a ON a.scope=p.scope AND a.id=p.artifact
JOIN retention_entry r ON r.scope=a.scope AND r.artifact=a.id
WHERE a.origin='observed' AND (r.expires_us IS NULL OR r.pinned=1)
GROUP BY p.source,p.stream;
-- collection_gaps
SELECT source,stream,reason,count(*) FROM gap WHERE scope=? GROUP BY source,stream,reason;
-- scope_frontiers
SELECT source,id,next_seq,retired_through FROM stream WHERE scope=? ORDER BY source,id;
-- scope_gaps
SELECT source,stream,seq,start_us,end_us,reason,detail FROM gap WHERE scope=? ORDER BY seq DESC LIMIT 32;
-- timeline
SELECT a.ord,a.id,a.kind,a.origin,a.source,a.representation,a.occurred_us,a.recorded_us,r.resource_id
FROM artifact a LEFT JOIN resource_member r ON r.scope=a.scope AND r.artifact=a.id AND r.relation='original'
WHERE a.scope=? AND a.ord<=? AND a.occurred_us>=? AND a.occurred_us<? AND a.kind NOT LIKE 'coverage.%'
AND (a.occurred_us<? OR (a.occurred_us=? AND a.id<?))
AND (?='all' OR a.kind=?)
ORDER BY a.occurred_us DESC,a.id DESC LIMIT 65;
-- process_execution
SELECT a.id,a.occurred_us FROM resource_member r JOIN artifact a ON a.scope=r.scope AND a.id=r.artifact
WHERE r.scope=? AND r.resource_id=? AND r.relation='original' AND a.source=? AND a.representation='process.events'
AND a.origin='observed' AND a.ord<=? ORDER BY a.occurred_us,a.id LIMIT 3;
-- process_exit_candidates
SELECT a.id,a.occurred_us FROM artifact a JOIN part f ON f.scope=a.scope AND f.artifact=a.id AND f.key='fields'
WHERE a.scope=? AND a.source=? AND a.ord<=? AND a.representation='process.events' AND a.origin='observed'
AND a.occurred_us>=? AND a.occurred_us<=? AND json_extract(CAST(f.bytes AS TEXT),'$.pid')=?
AND json_extract(CAST(f.bytes AS TEXT),'$.image')=? AND json_extract(CAST(f.bytes AS TEXT),'$.session')=?
ORDER BY a.occurred_us,a.id LIMIT 33;
-- scope_cut
SELECT coalesce((SELECT seq FROM sqlite_sequence WHERE name='artifact'),0) FROM scope WHERE id=?;
-- lineage_originals
WITH RECURSIVE lineage(id) AS (SELECT ?2 UNION SELECT i.original FROM input i JOIN lineage l ON i.consumer=l.id WHERE i.scope=?1)
SELECT a.ord,a.id,a.kind,a.source,a.representation,a.occurred_us,a.recorded_us,r.resource_id
FROM lineage l JOIN artifact a ON a.id=l.id AND a.scope=?3
JOIN resource_member r ON r.scope=a.scope AND r.artifact=a.id AND r.relation='original'
WHERE a.scope=?4 AND a.origin='observed';
-- closure
WITH RECURSIVE affected(id) AS (SELECT value FROM json_each(?2) UNION SELECT e.consumer FROM dependency_edge e JOIN affected a ON e.scope=?1 AND e.original=a.id LIMIT 4097)
SELECT a.id,a.source,a.ord FROM affected x CROSS JOIN artifact a ON a.id=x.id AND a.scope=?1 ORDER BY a.ord DESC;
-- withdraw_generation
UPDATE generation SET selected=0,state='retiring' WHERE scope=?1 AND id IN (SELECT generation FROM feed WHERE scope=?1 AND artifact=?2) AND state<>'retired';
-- withdraw_feed
UPDATE feed SET artifact=NULL,external_id=NULL,operation=NULL,state='withdrawn' WHERE scope=? AND artifact=?;
-- remove_selection
DELETE FROM selection_state WHERE scope=?1 AND (artifact=?2 OR decision_artifact=?2);
-- remove_owner_target
DELETE FROM owner_version WHERE scope=?1 AND target=?2;
-- remove_work
DELETE FROM work WHERE scope=?1 AND (target=?2 OR manifest=?2 OR result=?2);
-- reset_head
UPDATE working_head SET measured=NULL,measured_through=0,interpreted=NULL,interpreted_through=0,revision=revision+1 WHERE scope=?1 AND measured=?2;
-- reset_interpreted
UPDATE working_head SET interpreted=NULL,interpreted_through=0,revision=revision+1 WHERE scope=?1 AND interpreted=?2;
-- remove_unit_manifest
DELETE FROM interpretation_unit WHERE scope=?1 AND manifest=?2;
-- reset_unit_result
UPDATE interpretation_unit SET result=NULL,state='pending',reason='support_withdrawn' WHERE scope=?1 AND result=?2;
-- remove_task_focus
DELETE FROM task_focus WHERE scope=?1 AND (basis=?2 OR task IN (SELECT t.task FROM current_task t JOIN task_revision r ON r.scope=t.scope AND r.task=t.task AND r.revision=t.revision WHERE t.scope=?1 AND (r.artifact=?2 OR t.closure_artifact=?2)));
-- remove_task_edges
DELETE FROM task_prerequisite WHERE scope=?1 AND (basis=?2 OR task IN (SELECT t.task FROM current_task t JOIN task_revision r ON r.scope=t.scope AND r.task=t.task AND r.revision=t.revision WHERE t.scope=?1 AND (r.artifact=?2 OR t.closure_artifact=?2)) OR prerequisite IN (SELECT t.task FROM current_task t JOIN task_revision r ON r.scope=t.scope AND r.task=t.task AND r.revision=t.revision WHERE t.scope=?1 AND (r.artifact=?2 OR t.closure_artifact=?2)));
-- clear_task_parent
UPDATE current_task SET parent_task=NULL WHERE scope=?1 AND parent_task IN (SELECT t.task FROM current_task t JOIN task_revision r ON r.scope=t.scope AND r.task=t.task AND r.revision=t.revision WHERE t.scope=?1 AND (r.artifact=?2 OR t.closure_artifact=?2));
-- remove_task
DELETE FROM current_task WHERE scope=?1 AND (closure_artifact=?2 OR EXISTS(SELECT 1 FROM task_revision r WHERE r.scope=current_task.scope AND r.task=current_task.task AND r.revision=current_task.revision AND r.artifact=?2));
-- remove_task_claim
DELETE FROM current_task_claim WHERE scope=? AND artifact=?;
-- rediscover
UPDATE stage_cursor SET scanned=0 WHERE scope=? AND stage='extract' AND version='1';
-- measured_exists
SELECT 1 FROM context_demand WHERE scope=?1 AND original_ord=?2
UNION ALL SELECT 1 FROM interpretation_member m JOIN interpretation_unit u ON u.scope=m.scope AND u.unit_ord=m.unit_ord WHERE m.scope=?1 AND m.original_ord=?2 AND u.manifest IS NOT NULL LIMIT 1;
-- demand_create
INSERT INTO context_demand(scope,original_ord,original) VALUES(?,?,?);
-- demand_rows
SELECT a.ord,a.id,a.kind,a.source,a.representation,a.occurred_us,a.recorded_us,r.resource_id
FROM context_demand d JOIN artifact a ON a.scope=d.scope AND a.id=d.original
JOIN resource_member r ON r.scope=a.scope AND r.artifact=a.id AND r.relation='original'
WHERE d.scope=? ORDER BY d.original_ord LIMIT 9;
-- demand_remove
DELETE FROM context_demand WHERE scope=? AND original_ord=?;
-- demand_count
SELECT count(*) FROM context_demand WHERE scope=?;
-- restore_measured
UPDATE working_head SET measured=(SELECT manifest FROM interpretation_unit WHERE scope=?1 AND state<>'excluded' AND manifest IS NOT NULL ORDER BY last_ord DESC LIMIT 1), measured_through=coalesce((SELECT max(last_ord) FROM interpretation_unit WHERE scope=?1 AND state<>'excluded' AND manifest IS NOT NULL),0),revision=revision+1 WHERE scope=?1 AND measured IS NULL AND EXISTS(SELECT 1 FROM interpretation_unit WHERE scope=?1 AND state<>'excluded' AND manifest IS NOT NULL);
-- restore_interpreted
UPDATE working_head SET interpreted=(SELECT result FROM interpretation_unit WHERE scope=?1 AND result IS NOT NULL AND last_ord<=working_head.measured_through ORDER BY last_ord DESC LIMIT 1), interpreted_through=coalesce((SELECT max(last_ord) FROM interpretation_unit WHERE scope=?1 AND result IS NOT NULL AND last_ord<=working_head.measured_through),0),revision=revision+1 WHERE scope=?1 AND interpreted IS NULL AND EXISTS(SELECT 1 FROM interpretation_unit WHERE scope=?1 AND result IS NOT NULL AND last_ord<=working_head.measured_through);
-- retention_policy
INSERT INTO retention_policy(scope,class,revision,ttl_us,byte_budget,cap_mode) VALUES(?,?,1,?,?,'pause');
-- retention_capacity
SELECT revision,ttl_us,byte_budget,used_bytes FROM retention_policy WHERE scope=? AND class=?;
-- storage_usage
SELECT page_count*page_size,freelist_count*page_size,coalesce((SELECT sum(used_bytes) FROM retention_policy),0)
FROM pragma_page_count,pragma_freelist_count,pragma_page_size;
-- artifact_bytes
SELECT coalesce(sum(length(bytes)),0) FROM part WHERE scope=? AND artifact=?;
-- retention_record
INSERT INTO retention_entry(scope,artifact,class,policy_revision,expires_us,pinned,bytes) VALUES(?,?,?,?,?,0,?);
-- retention_deadline
SELECT expires_us,pinned FROM retention_entry WHERE scope=? AND artifact=?;
-- retention_baseline
SELECT scope,class,used_bytes FROM retention_policy;
-- retention_status
SELECT class,ttl_us,byte_budget,cap_mode,used_bytes,item_count FROM retention_policy WHERE scope=? ORDER BY class;
-- next_deadline
SELECT min(expires_us) FROM retention_entry WHERE scope=? AND pinned=0 AND expires_us IS NOT NULL;
-- retention_due
SELECT artifact FROM retention_entry WHERE scope=? AND pinned=0 AND expires_us<=? ORDER BY expires_us,artifact LIMIT 64;
-- mark_expired
INSERT OR IGNORE INTO tombstone SELECT scope,source,native_key,native_rev,'expired' FROM artifact WHERE scope=? AND id=?;
-- stopped_basis
SELECT gate_epoch,coalesce((SELECT seq FROM sqlite_sequence WHERE name='artifact'),0)
FROM profile WHERE profile_id=? AND store_id=? AND config_rev=? AND guard_token=? AND config_digest=CAST(? AS BLOB) AND mode='disarmed';
-- expiry_affected
WITH RECURSIVE affected(scope,id) AS (
 SELECT scope,artifact FROM retention_entry WHERE pinned=0 AND expires_us<=?
 UNION SELECT e.scope,e.consumer FROM dependency_edge e JOIN affected a ON e.scope=a.scope AND e.original=a.id
)
SELECT count(*) FROM affected;
-- expiry_preview
SELECT scope,class,count(*),sum(bytes) FROM retention_entry WHERE pinned=0 AND expires_us<=? GROUP BY scope,class ORDER BY scope,class;
-- task_current_create
INSERT INTO current_task(scope,task,revision,status) VALUES(?,?,1,'unresolved');
-- task_question_create
INSERT INTO task_question_event(scope,task,question,status,artifact) VALUES(?,?,?,'open',?);
-- task_current_rows
SELECT t.task,t.status,r.artifact FROM current_task t JOIN task_revision r ON r.scope=t.scope AND r.task=t.task AND r.revision=t.revision JOIN artifact a ON a.scope=r.scope AND a.id=r.artifact WHERE t.scope=? ORDER BY a.ord DESC LIMIT 32;
-- answer_candidates
SELECT a.ord,a.id,a.kind,a.source,a.representation,a.occurred_us,a.recorded_us,r.resource_id,f.part
FROM search_fts f JOIN artifact a ON a.scope=f.scope AND a.id=f.artifact
JOIN resource_member r ON r.scope=a.scope AND r.artifact=a.id AND r.relation='original'
JOIN part p ON p.scope=a.scope AND p.artifact=a.id AND p.key=f.part
JOIN retention_entry t ON t.scope=a.scope AND t.artifact=a.id
WHERE search_fts MATCH ?1 AND a.scope=?2 AND a.ord<=?3 AND p.fidelity IN ('source_text','structured')
AND (a.source,a.representation) IN (SELECT json_extract(value,'$[0]'),json_extract(value,'$[1]') FROM json_each(?4))
AND (t.expires_us IS NULL OR t.pinned=1 OR t.expires_us>?5)
ORDER BY bm25(search_fts),a.occurred_us DESC,a.ord DESC,f.part LIMIT 65;
-- index_fields
INSERT INTO search_fts(scope,artifact,part,body) VALUES(?,?,'fields',?);
-- task_selected_revision
SELECT t.revision,r.artifact FROM current_task t JOIN task_revision r ON r.scope=t.scope AND r.task=t.task AND r.revision=t.revision WHERE t.scope=? AND t.task=?;
-- memory_selection
SELECT revision,artifact,decision_artifact FROM selection_state WHERE scope=? AND selection_key=? AND state='current';
-- memory_next_revision
SELECT coalesce(max(revision),0)+1 FROM selection_state WHERE scope=? AND selection_key=?;
-- memory_select
INSERT INTO selection_state(scope,selection_key,revision,artifact,state,decision_artifact,decision_ord) VALUES(?,?,?,?,'current',?,?);
-- memory_supersede
UPDATE selection_state SET state='superseded' WHERE scope=? AND selection_key=? AND state='current';
-- memory_withdraw_selection
UPDATE generation SET state='retiring',selected=0 WHERE scope=?1 AND state<>'retired' AND EXISTS (SELECT 1 FROM feed f WHERE f.scope=generation.scope AND f.generation=generation.id AND f.selection_key=?2);
-- memory_retire
SELECT id FROM generation WHERE scope=? AND fingerprint=? AND state='retiring' ORDER BY cut LIMIT 1;
-- memory_pending
SELECT g.id,f.seq,f.selection_key,f.artifact,f.external_id,f.operation,f.state FROM generation g JOIN feed f ON f.scope=g.scope AND f.generation=g.id WHERE g.scope=? AND g.fingerprint=? AND g.state='building' AND f.state IN ('pending','issued','unknown') ORDER BY g.cut,f.seq LIMIT 1;
-- memory_segment_count
SELECT count(*) FROM generation WHERE scope=? AND state<>'retired';
-- memory_unfed
SELECT s.selection_key,s.artifact,s.decision_ord FROM selection_state s WHERE s.scope=? AND s.state='current' AND NOT EXISTS(SELECT 1 FROM feed f JOIN generation g ON g.scope=f.scope AND g.id=f.generation WHERE f.scope=s.scope AND f.artifact=s.artifact AND g.fingerprint=? AND g.state IN ('building','ready','retiring')) ORDER BY s.decision_ord LIMIT 64;
-- memory_generation
INSERT INTO generation(scope,id,engine,fingerprint,scope_epoch,partition_id,cut,state,selected) SELECT ?,?,'hindsight',?,epoch,?,?,'building',0 FROM scope WHERE id=? AND state='enabled' AND id=?;
-- memory_feed
INSERT INTO feed(scope,generation,seq,selection_key,artifact,external_id,operation,state) VALUES(?,?,?,?,?,?,?,'pending');
-- memory_issue
UPDATE feed SET state='issued' WHERE scope=? AND generation=? AND seq=? AND state IN ('pending','issued','unknown');
-- memory_retiring
UPDATE generation SET selected=0,state='retiring' WHERE scope=? AND id=? AND state<>'retired';
-- memory_feed_state
SELECT g.state,f.state,s.state FROM feed f
JOIN generation g ON g.scope=f.scope AND g.id=f.generation
LEFT JOIN selection_state s ON s.scope=f.scope AND s.artifact=f.artifact
WHERE f.scope=? AND f.generation=? AND f.seq=? AND f.artifact=? AND f.operation=? AND f.external_id=?;
-- memory_applied
UPDATE feed SET state='applied' WHERE scope=? AND generation=? AND seq=? AND operation=? AND state='issued';
-- memory_ready
UPDATE generation SET state='ready',selected=1 WHERE scope=?1 AND id=?2 AND state='building' AND EXISTS(SELECT 1 FROM feed f WHERE f.scope=?1 AND f.generation=?2) AND NOT EXISTS(SELECT 1 FROM feed f LEFT JOIN selection_state s ON s.scope=f.scope AND s.artifact=f.artifact WHERE f.scope=?1 AND f.generation=?2 AND (f.state<>'applied' OR s.state IS NOT 'current'));
-- memory_outstanding
SELECT count(*) FROM feed WHERE scope=? AND generation=? AND state<>'applied';
-- memory_unknown
UPDATE feed SET state='unknown' WHERE scope=? AND generation=? AND seq=? AND operation=? AND state='issued';
-- memory_retired
UPDATE generation SET state='retired',selected=0 WHERE scope=? AND id=? AND state='retiring';
-- memory_ready_generations
SELECT id FROM generation WHERE scope=? AND fingerprint=? AND cut<=? AND state='ready' AND selected=1 ORDER BY cut DESC,id LIMIT 32;
-- memory_generation_members
SELECT artifact FROM feed WHERE scope=? AND generation=? AND state='applied' ORDER BY seq LIMIT 9;
-- memory_candidate
SELECT f.artifact FROM feed f JOIN generation g ON g.scope=f.scope AND g.id=f.generation JOIN selection_state s ON s.scope=f.scope AND s.artifact=f.artifact WHERE f.scope=? AND g.id=? AND f.external_id=? AND g.cut<=? AND g.state='ready' AND g.selected=1 AND f.state='applied' AND s.state='current';
-- selection_support
SELECT x.original,x.part,x.lo,x.hi FROM selection_state s JOIN support x ON x.scope=s.scope AND x.consumer=s.decision_artifact WHERE s.scope=? AND s.artifact=? AND s.state='current' ORDER BY x.original,x.part,x.lo LIMIT 16;
-- linked_task_passage
SELECT a.id,x.original,x.part,x.lo,x.hi FROM selection_state s
JOIN current_task_claim c ON c.scope=s.scope AND c.artifact=s.decision_artifact
JOIN current_task_claim link ON link.scope=c.scope AND link.task=c.task AND link.claim='resource'
JOIN artifact a ON a.scope=link.scope AND a.id=link.artifact
JOIN support x ON x.scope=a.scope AND x.consumer=a.id AND x.claim='resource'
WHERE s.scope=? AND s.artifact=? AND s.state='current' AND c.claim<>'resource'
AND a.origin='declared' AND a.ord<=? LIMIT 1;
-- memory_counts
SELECT state,count(*) FROM generation WHERE scope=? GROUP BY state;
-- task_revision_next
INSERT INTO task_revision(scope,task,revision,artifact) VALUES(?,?,?,?);
-- task_current_advance
UPDATE current_task SET revision=? WHERE scope=? AND task=? AND revision=?;
-- owner_correction
INSERT INTO owner_version(scope,subject,rev,artifact,target,status) VALUES(?,?,?,?,?,'current');
-- owner_supersede
UPDATE owner_version SET status='superseded' WHERE scope=? AND subject=? AND status='current';
-- scope_epochs
SELECT id,epoch FROM scope;
-- restriction_fence
SELECT p.gate_epoch,c.epoch FROM profile p JOIN scope c ON c.id=? WHERE p.singleton=1 AND p.profile_id=? AND p.store_id=? AND p.guard_token=? AND p.mode='disarmed' AND c.state='enabled';
-- restriction_origins
SELECT e.binding,e.origin_domain,e.first_pos,e.last_pos,e.occurrence_key FROM evidence_origin e WHERE e.scope=? AND e.artifact=? ORDER BY e.binding,e.origin_domain,e.first_pos;
-- restriction_victims
SELECT DISTINCT artifact FROM evidence_origin WHERE scope=? AND binding=? AND ((? IS NULL AND occurrence_key IS NULL AND origin_domain=? AND first_pos<=? AND last_pos>=?) OR (occurrence_key IS NOT NULL AND occurrence_key=CAST(? AS BLOB))) LIMIT 257;
-- restriction_block
INSERT OR IGNORE INTO origin_block(scope,binding,id,origin_domain,first_pos,last_pos,occurrence_key) VALUES(?,?,?,?,?,?,CAST(? AS BLOB));
-- restriction_scope
UPDATE scope SET epoch=epoch+1 WHERE id=? AND epoch=? AND state='enabled';
-- restriction_token
UPDATE profile SET guard_token=?,gate_epoch=gate_epoch+1 WHERE singleton=1 AND profile_id=? AND store_id=? AND guard_token=? AND mode='disarmed';
-- restriction_committed
SELECT result_ref FROM operation WHERE id=? AND kind='forget' AND scope=? AND guard_next=? AND digest=CAST(? AS BLOB) AND phase='committed';
-- task_candidates
WITH eligible AS (
 SELECT t.task,r.revision,r.artifact,a.occurred_us,t.revision AS current_revision,h.artifact AS current_artifact,
 row_number() OVER(PARTITION BY t.task ORDER BY a.occurred_us DESC,a.ord DESC) AS rank
 FROM resource_member m JOIN task_revision r ON r.scope=m.scope AND r.artifact=m.artifact
 JOIN current_task t ON t.scope=r.scope AND t.task=r.task
 JOIN task_revision h ON h.scope=t.scope AND h.task=t.task AND h.revision=t.revision
 JOIN artifact a ON a.scope=r.scope AND a.id=r.artifact
 WHERE m.scope=? AND m.resource_id=? AND m.relation='task' AND a.occurred_us<=?
) SELECT task,revision,artifact,occurred_us,current_revision,current_artifact FROM eligible
 WHERE rank=1 ORDER BY occurred_us DESC,revision DESC LIMIT 4;
-- task_resource
INSERT OR IGNORE INTO resource_member(scope,resource_id,artifact,relation,basis) VALUES(?,?,?,'task',NULL);
-- task_resource_copy
INSERT OR IGNORE INTO resource_member(scope,resource_id,artifact,relation,basis)
SELECT scope,resource_id,?,'task',NULL FROM resource_member WHERE scope=? AND artifact=? AND relation='task';
-- task_next_revision
INSERT INTO task_counter(scope,task,revision) VALUES(?,?,1)
ON CONFLICT(scope,task) DO UPDATE SET revision=task_counter.revision+1 RETURNING revision;
-- task_parent
UPDATE current_task SET parent_task=? WHERE scope=? AND task=? AND parent_task IS NULL;
-- task_focus_update
INSERT INTO task_focus(scope,task,basis) VALUES(?,?,?)
ON CONFLICT(scope) DO UPDATE SET task=excluded.task,basis=excluded.basis;
-- task_claim_rows
SELECT claim,artifact FROM current_task_claim WHERE scope=? AND task=? ORDER BY claim;
-- task_question_rows
WITH ranked AS (
 SELECT q.question,q.status,q.artifact,a.occurred_us,a.ord,
 row_number() OVER(PARTITION BY q.question ORDER BY a.occurred_us DESC,a.ord DESC) AS rank
 FROM task_question_event q JOIN artifact a ON a.scope=q.scope AND a.id=q.artifact
 WHERE q.scope=?1 AND q.task=?2 AND (?3 IS NULL OR a.ord<=?3) AND (?4 IS NULL OR a.occurred_us<=?4)
) SELECT question,status,artifact,occurred_us FROM ranked WHERE rank=1 AND status='open'
 ORDER BY occurred_us DESC,ord DESC LIMIT 32;
-- task_undated
SELECT e.claim,e.artifact FROM task_claim_event e JOIN artifact a ON a.scope=e.scope AND a.id=e.artifact
WHERE e.scope=? AND e.task=? AND a.occurred_us IS NULL ORDER BY a.ord DESC LIMIT 32;
-- task_has_owner_field
SELECT 1 FROM current_task_claim c JOIN artifact a ON a.scope=c.scope AND a.id=c.artifact
WHERE c.scope=? AND c.task=? AND c.claim=? AND a.origin='declared';
-- task_effective
SELECT a.occurred_us FROM current_task t JOIN task_revision r ON r.scope=t.scope AND r.task=t.task AND r.revision=t.revision JOIN artifact a ON a.scope=r.scope AND a.id=r.artifact WHERE t.scope=? AND t.task=?;
-- task_claim_event
INSERT INTO task_claim_event(scope,task,claim,artifact) VALUES(?,?,?,?);
-- task_claim_refresh
INSERT INTO current_task_claim(scope,task,claim,artifact)
SELECT e.scope,e.task,e.claim,e.artifact FROM task_claim_event e JOIN artifact a ON a.scope=e.scope AND a.id=e.artifact
WHERE e.scope=? AND e.task=? AND e.claim=? AND a.occurred_us IS NOT NULL
ORDER BY (a.origin='declared') DESC,a.occurred_us DESC,a.ord DESC LIMIT 1
ON CONFLICT(scope,task,claim) DO UPDATE SET artifact=excluded.artifact;
-- task_claim_recover
UPDATE current_task_claim SET artifact=(SELECT e.artifact FROM task_claim_event e JOIN artifact a ON a.scope=e.scope AND a.id=e.artifact
 WHERE e.scope=current_task_claim.scope AND e.task=current_task_claim.task AND e.claim=current_task_claim.claim AND a.occurred_us IS NOT NULL AND e.artifact<>?2
 ORDER BY (a.origin='declared') DESC,a.occurred_us DESC,a.ord DESC LIMIT 1)
 WHERE scope=?1 AND artifact=?2 AND EXISTS(SELECT 1 FROM task_claim_event e JOIN artifact a ON a.scope=e.scope AND a.id=e.artifact WHERE e.scope=current_task_claim.scope AND e.task=current_task_claim.task AND e.claim=current_task_claim.claim AND a.occurred_us IS NOT NULL AND e.artifact<>?2);
-- task_head_recover
UPDATE current_task SET revision=(SELECT r.revision FROM task_revision r JOIN artifact a ON a.scope=r.scope AND a.id=r.artifact
 WHERE r.scope=current_task.scope AND r.task=current_task.task AND r.artifact<>?2
 ORDER BY (a.occurred_us IS NOT NULL) DESC,a.occurred_us DESC,a.ord DESC LIMIT 1)
 WHERE scope=?1 AND EXISTS(SELECT 1 FROM task_revision r WHERE r.scope=current_task.scope AND r.task=current_task.task AND r.revision=current_task.revision AND r.artifact=?2)
 AND EXISTS(SELECT 1 FROM task_revision r WHERE r.scope=current_task.scope AND r.task=current_task.task AND r.artifact<>?2);
-- task_unclose
UPDATE current_task SET closure_artifact=NULL,status='unresolved' WHERE scope=? AND closure_artifact=?;
-- task_owner_status
UPDATE current_task SET status=?,closure_artifact=? WHERE scope=? AND task=?;
-- task_at_cut
SELECT r.artifact,a.occurred_us,r.revision FROM task_revision r JOIN artifact a ON a.scope=r.scope AND a.id=r.artifact
 WHERE r.scope=? AND r.task=? AND a.ord<=? AND a.occurred_us<=?
 ORDER BY a.occurred_us DESC,a.ord DESC LIMIT 1;
-- task_claims_at_cut
WITH eligible AS (SELECT e.claim,e.artifact,row_number() OVER(PARTITION BY e.claim ORDER BY
 (a.origin='declared') DESC,a.occurred_us DESC,a.ord DESC) AS rank
 FROM task_claim_event e JOIN artifact a ON a.scope=e.scope AND a.id=e.artifact
 WHERE e.scope=? AND e.task=? AND a.ord<=? AND a.occurred_us<=?)
 SELECT claim,artifact FROM eligible WHERE rank=1 ORDER BY claim;
-- task_claim_selected
SELECT c.claim,c.artifact FROM current_task_claim c WHERE c.scope=? AND c.task=? AND c.artifact=?;
-- backup_cut
SELECT coalesce((SELECT seq FROM sqlite_sequence WHERE name='artifact'),0);
-- backup_counts
SELECT scope,count(*) FROM artifact GROUP BY scope ORDER BY scope;
-- backup_streams
SELECT scope,source,id,writer_generation,next_seq,checkpoint,retired_through FROM stream ORDER BY scope,source,id;
-- backup_banks
SELECT scope,id,engine,fingerprint,partition_id,cut FROM generation WHERE state<>'retired' ORDER BY scope,id;
-- backup_tombstones
SELECT scope,source,native_key,native_rev,reason FROM tombstone ORDER BY scope,source,native_key,native_rev LIMIT 100001;
-- restore_identity
UPDATE profile SET store_id=?,gate_epoch=gate_epoch+1,mode='disarmed' WHERE profile_id=? AND store_id=? AND guard_token=? AND config_rev=? AND config_digest=CAST(? AS BLOB) AND mode='disarmed';
-- restore_frontier
UPDATE stream SET writer_generation=?,next_seq=?,checkpoint=CAST(? AS BLOB),retired_through=max(retired_through,?) WHERE scope=? AND source=? AND id=? AND next_seq=?;
-- restore_marker
INSERT INTO tombstone(scope,source,native_key,native_rev,reason) VALUES(?,?,CAST(? AS BLOB),CAST(? AS BLOB),?)
ON CONFLICT(scope,source,native_key,native_rev) DO UPDATE SET reason=CASE WHEN tombstone.reason='forgotten' THEN 'forgotten' ELSE excluded.reason END;
-- restore_marker_victims
SELECT a.scope,a.id,t.reason FROM artifact a JOIN tombstone t ON t.scope=a.scope AND t.source=a.source AND t.native_key=a.native_key AND t.native_rev=a.native_rev ORDER BY a.ord LIMIT 64;
-- restore_pending_work
DELETE FROM work WHERE state<>'accepted';
-- restore_withdraw_banks
UPDATE generation SET state='retiring',selected=0 WHERE state<>'retired';
-- restore_bank
INSERT INTO generation(scope,id,engine,fingerprint,scope_epoch,partition_id,cut,state,selected)
SELECT ?,?,?,?,epoch,?,?,'retiring',0 FROM scope WHERE id=?
ON CONFLICT(scope,id) DO UPDATE SET state='retiring',selected=0;
-- restore_opaque_consumers
SELECT scope,consumer FROM generation_use LIMIT 64;
-- restore_scopes
SELECT id FROM scope ORDER BY id;

-- restore_ordinal
UPDATE sqlite_sequence SET seq=max(seq,?) WHERE name='artifact';
-- restore_ordinal_seed
INSERT INTO sqlite_sequence(name,seq) SELECT 'artifact',? WHERE NOT EXISTS(SELECT 1 FROM sqlite_sequence WHERE name='artifact');

-- restriction_counts
WITH RECURSIVE roots(id) AS (
 SELECT DISTINCT e.artifact FROM evidence_origin e JOIN evidence_origin o
 ON e.scope=o.scope AND e.binding=o.binding
 WHERE o.scope=?1 AND o.artifact=?2 AND ((o.occurrence_key IS NOT NULL AND e.occurrence_key=o.occurrence_key)
 OR (o.occurrence_key IS NULL AND e.occurrence_key IS NULL AND e.origin_domain=o.origin_domain
 AND e.first_pos<=o.last_pos AND e.last_pos>=o.first_pos))
), affected(id) AS (SELECT id FROM roots UNION SELECT e.consumer FROM dependency_edge e JOIN affected a ON e.scope=?1 AND e.original=a.id)
SELECT (SELECT count(*) FROM roots),count(*) FROM affected x JOIN artifact a ON a.scope=?1 AND a.id=x.id;
-- restriction_targets
WITH RECURSIVE roots(id) AS (
 SELECT DISTINCT e.artifact FROM evidence_origin e JOIN evidence_origin o
 ON e.scope=o.scope AND e.binding=o.binding
 WHERE o.scope=?1 AND o.artifact=?2 AND ((o.occurrence_key IS NOT NULL AND e.occurrence_key=o.occurrence_key)
 OR (o.occurrence_key IS NULL AND e.occurrence_key IS NULL AND e.origin_domain=o.origin_domain
 AND e.first_pos<=o.last_pos AND e.last_pos>=o.first_pos))
), affected(id) AS (SELECT id FROM roots UNION SELECT e.consumer FROM dependency_edge e JOIN affected a ON e.scope=?1 AND e.original=a.id)
INSERT INTO restriction_target(operation,ord,artifact,source)
SELECT ?3,a.ord,a.id,a.source FROM affected x JOIN artifact a ON a.scope=?1 AND a.id=x.id;
-- restriction_begin
INSERT INTO operation(id,kind,scope,owner_key,digest,phase,guard_next,payload,updated_us)
VALUES(?,'forget',?,CAST(? AS BLOB),CAST(? AS BLOB),'withdrawing',?,CAST(? AS BLOB),?);
-- restriction_pending
SELECT payload FROM operation WHERE id=? AND kind='forget' AND scope=? AND owner_key=CAST(? AS BLOB)
AND digest=CAST(? AS BLOB) AND guard_next=? AND phase='withdrawing';
-- restriction_batch
SELECT artifact,source,ord FROM restriction_target WHERE operation=? ORDER BY ord DESC LIMIT 64;
-- restriction_remaining
SELECT count(*) FROM restriction_target WHERE operation=?;
-- restriction_remove_target
DELETE FROM restriction_target WHERE operation=? AND ord=?;
-- restriction_finish
UPDATE operation SET phase='committed',payload=NULL,result_ref=?,updated_us=? WHERE id=? AND phase='withdrawing'
AND NOT EXISTS(SELECT 1 FROM restriction_target WHERE operation=operation.id);

-- corpus_originals
SELECT a.ord,a.id,a.kind,a.source,a.representation,a.occurred_us,a.recorded_us,r.resource_id
FROM artifact a JOIN resource_member r ON r.scope=a.scope AND r.artifact=a.id AND r.relation='original'
WHERE a.scope=? AND a.ord<=? AND a.origin='observed' AND a.occurred_us>=? AND a.occurred_us<?
AND (a.occurred_us<? OR (a.occurred_us=? AND a.id<?))
ORDER BY a.occurred_us DESC,a.id DESC LIMIT 5;
-- corpus_parts
SELECT key FROM part WHERE scope=? AND artifact=? ORDER BY key LIMIT 16;
