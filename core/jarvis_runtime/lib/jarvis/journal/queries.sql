-- profile
INSERT INTO profile VALUES(1,?,?,1,?,1,CAST(? AS BLOB),'disarmed');
-- scope
INSERT INTO scope VALUES(?,1,'enabled');
-- binding
INSERT INTO binding VALUES(?,?,'editor',?,1,?,1);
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
AND b.enabled=1 AND b.adapter='editor' AND b.locator_ref=? AND b.rules=?
AND b.policy_rev=? AND c.epoch=? AND p.store_id=? AND p.gate_epoch=? AND p.mode='ready';
-- handoff
UPDATE stream SET writer_generation=writer_generation+1
WHERE scope=? AND source=? AND id=? AND writer_generation=?
AND EXISTS (SELECT 1 FROM profile WHERE gate_epoch=? AND store_id=?);
-- replay
SELECT a.digest,r.state,r.artifact,d.seq FROM batch_ack a
JOIN receipt r ON r.scope=a.scope AND r.source=a.source AND r.stream=a.stream AND r.seq=a.first_seq
LEFT JOIN duplicate_position d ON d.scope=r.scope AND d.source=r.source AND d.stream=r.stream AND d.seq=r.seq
WHERE a.scope=? AND a.source=? AND a.stream=? AND a.first_seq=? AND a.end_seq=a.first_seq AND r.end_seq=r.seq;
-- blocked
SELECT 1 FROM tombstone WHERE scope=? AND source=? AND native_key=CAST(? AS BLOB) AND native_rev=CAST(? AS BLOB)
UNION ALL SELECT 1 FROM origin_block WHERE scope=? AND binding=?
AND ((origin_domain=? AND first_pos<=? AND last_pos>=?) OR (from_us<=? AND until_us>?)) LIMIT 1;
-- existing
SELECT id,digest FROM artifact WHERE scope=? AND source=? AND native_key=CAST(? AS BLOB) AND native_rev=CAST(? AS BLOB);
-- artifact
INSERT INTO artifact(scope,id,kind,version,origin,occurred_us,recorded_us,source,native_key,native_rev,digest)
VALUES(?,?,'editor.change',1,'observed',?,?,?,CAST(? AS BLOB),CAST(? AS BLOB),CAST(? AS BLOB));
-- part
INSERT INTO part VALUES(?,?,?,?,?,CAST(? AS BLOB),CAST(? AS BLOB),NULL);
-- origin
INSERT INTO evidence_origin VALUES(?,?,?,?,?,?,NULL,?,?);
-- resource
INSERT INTO resource_member VALUES(?,?,?,'original',NULL);
-- receipt
INSERT INTO receipt VALUES(?,?,?,?,?,CAST(? AS BLOB),?,?);
-- duplicate
INSERT INTO duplicate_position VALUES(?,?,?,?);
-- ack
INSERT INTO batch_ack VALUES(?,?,?,?,?,CAST(? AS BLOB));
-- advance
UPDATE stream SET next_seq=next_seq+1, checkpoint=CAST(? AS BLOB)
WHERE scope=? AND source=? AND id=? AND writer_generation=? AND next_seq=? AND checkpoint IS CAST(? AS BLOB);
-- block
INSERT OR IGNORE INTO origin_block(scope,binding,id,origin_domain,first_pos,last_pos) VALUES(?,?,?,?,?,?);
-- victims
SELECT a.id FROM artifact a JOIN evidence_origin e ON a.scope=e.scope AND a.id=e.artifact
WHERE a.scope=? AND e.binding=? AND e.origin_domain=? AND e.first_pos<=? AND e.last_pos>=? LIMIT 257;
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
WHERE r.scope=? AND r.resource_id=? AND a.source=? AND a.kind='editor.change'
ORDER BY a.occurred_us DESC,a.ord DESC LIMIT 8;
-- selection
SELECT config_rev,config_digest FROM profile WHERE singleton=1 AND profile_id=? AND store_id=? AND guard_token=?;
-- activate
UPDATE profile SET config_rev=config_rev+1,config_digest=CAST(? AS BLOB),gate_epoch=gate_epoch+1
WHERE singleton=1 AND profile_id=? AND store_id=? AND guard_token=? AND mode='disarmed'
AND config_rev=? AND config_digest=CAST(? AS BLOB);
-- command
INSERT INTO operation(id,kind,owner_key,digest,phase,result_ref,updated_us)
VALUES(?,'settings',CAST(? AS BLOB),CAST(? AS BLOB),'committed',?,?);
-- result
SELECT result_ref FROM operation WHERE id=? AND kind='settings' AND owner_key=CAST(? AS BLOB)
AND digest=CAST(? AS BLOB) AND phase='committed';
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
