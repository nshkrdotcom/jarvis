CREATE TABLE profile (
 singleton INTEGER PRIMARY KEY CHECK(singleton=1), profile_id TEXT NOT NULL UNIQUE,
 store_id TEXT NOT NULL, gate_epoch INTEGER NOT NULL CHECK(gate_epoch>0),
 guard_token TEXT NOT NULL, config_rev INTEGER NOT NULL CHECK(config_rev>0),
 config_digest BLOB NOT NULL CHECK(length(config_digest)=32),
 mode TEXT NOT NULL CHECK(mode IN ('disarmed','ready','maintenance','faulted'))
) STRICT;
-- statement
CREATE TABLE scope (
 id TEXT PRIMARY KEY, epoch INTEGER NOT NULL CHECK(epoch>0),
 state TEXT NOT NULL CHECK(state IN ('enabled','blocked','retired'))
) STRICT;
-- statement
CREATE TABLE binding (
 scope TEXT NOT NULL REFERENCES scope(id), id TEXT NOT NULL, adapter TEXT NOT NULL,
 locator_ref TEXT NOT NULL, policy_rev INTEGER NOT NULL CHECK(policy_rev>0),
 rules TEXT NOT NULL CHECK(json_valid(rules)), enabled INTEGER NOT NULL CHECK(enabled IN (0,1)),
 PRIMARY KEY(scope,id)
) STRICT;
-- statement
CREATE TABLE stream (
 scope TEXT NOT NULL, source TEXT NOT NULL, id TEXT NOT NULL,
 writer_generation INTEGER NOT NULL DEFAULT 0 CHECK(writer_generation>=0),
 next_seq INTEGER NOT NULL DEFAULT 1 CHECK(next_seq>0), checkpoint BLOB,
 retired_through INTEGER NOT NULL DEFAULT 0 CHECK(retired_through>=0 AND retired_through<next_seq),
 PRIMARY KEY(scope,source,id), FOREIGN KEY(scope,source) REFERENCES binding(scope,id)
) STRICT;
-- statement
CREATE TABLE artifact (
 ord INTEGER PRIMARY KEY AUTOINCREMENT, scope TEXT NOT NULL REFERENCES scope(id),
 id TEXT NOT NULL UNIQUE, kind TEXT NOT NULL, version INTEGER NOT NULL CHECK(version>0),
 origin TEXT NOT NULL CHECK(origin IN ('observed','declared','derived','inferred','verified')),
 occurred_us INTEGER, recorded_us INTEGER NOT NULL,
 source TEXT, representation TEXT, native_key BLOB, native_rev BLOB, digest BLOB NOT NULL CHECK(length(digest)=32),
 CHECK((source IS NULL AND representation IS NULL AND native_key IS NULL AND native_rev IS NULL) OR
       (source IS NOT NULL AND representation IS NOT NULL AND native_key IS NOT NULL AND native_rev IS NOT NULL)),
 UNIQUE(scope,id), UNIQUE(scope,source,native_key,native_rev),
 FOREIGN KEY(scope,source) REFERENCES binding(scope,id)
) STRICT;
-- statement
CREATE INDEX artifact_time ON artifact(scope,occurred_us,id);
-- statement
CREATE INDEX artifact_cut ON artifact(scope,ord);
-- statement
CREATE TABLE part (
 scope TEXT NOT NULL, artifact TEXT NOT NULL, key TEXT NOT NULL, media TEXT NOT NULL,
 fidelity TEXT NOT NULL CHECK(fidelity IN ('bytes','source_text','structured','partial','redacted','derived')),
 digest BLOB NOT NULL CHECK(length(digest)=32), bytes BLOB NOT NULL, extent TEXT CHECK(json_valid(extent)),
 PRIMARY KEY(scope,artifact,key), FOREIGN KEY(scope,artifact) REFERENCES artifact(scope,id) ON DELETE CASCADE
) STRICT;
-- statement
CREATE TABLE receipt (
 scope TEXT NOT NULL, source TEXT NOT NULL, stream TEXT NOT NULL, seq INTEGER NOT NULL CHECK(seq>0),
 end_seq INTEGER NOT NULL CHECK(end_seq>=seq), digest BLOB, artifact TEXT,
 state TEXT NOT NULL CHECK(state IN ('accepted','gap','retired')),
 CHECK((state='accepted' AND artifact IS NOT NULL AND seq=end_seq AND digest IS NOT NULL AND length(digest)=32)
    OR (state='gap' AND artifact IS NULL AND digest IS NOT NULL AND length(digest)=32)
    OR (state='retired' AND artifact IS NULL AND digest IS NULL)),
 PRIMARY KEY(scope,source,stream,seq),
 FOREIGN KEY(scope,source,stream) REFERENCES stream(scope,source,id),
 FOREIGN KEY(scope,artifact) REFERENCES artifact(scope,id)
) STRICT;
-- statement
CREATE TABLE duplicate_position (
 scope TEXT NOT NULL, source TEXT NOT NULL, stream TEXT NOT NULL, seq INTEGER NOT NULL,
 PRIMARY KEY(scope,source,stream,seq),
 FOREIGN KEY(scope,source,stream,seq) REFERENCES receipt(scope,source,stream,seq) ON DELETE CASCADE
) STRICT;
-- statement
CREATE TABLE batch_ack (
 scope TEXT NOT NULL, source TEXT NOT NULL, stream TEXT NOT NULL, first_seq INTEGER NOT NULL,
 end_seq INTEGER NOT NULL CHECK(end_seq>=first_seq), digest BLOB CHECK(digest IS NULL OR length(digest)=32),
 PRIMARY KEY(scope,source,stream,first_seq),
 FOREIGN KEY(scope,source,stream) REFERENCES stream(scope,source,id)
) STRICT;
-- statement
CREATE TABLE gap (
 scope TEXT NOT NULL, source TEXT NOT NULL, stream TEXT NOT NULL, seq INTEGER NOT NULL,
 start_us INTEGER, end_us INTEGER, reason TEXT NOT NULL, detail TEXT NOT NULL CHECK(json_valid(detail)),
 PRIMARY KEY(scope,source,stream,seq),
 FOREIGN KEY(scope,source,stream,seq) REFERENCES receipt(scope,source,stream,seq),
 CHECK(start_us IS NULL OR end_us IS NULL OR start_us<=end_us)
) STRICT;
-- statement
CREATE TABLE tombstone (
 scope TEXT NOT NULL, source TEXT NOT NULL, native_key BLOB NOT NULL, native_rev BLOB NOT NULL,
 reason TEXT NOT NULL DEFAULT 'forgotten' CHECK(reason IN ('forgotten','expired')),
 PRIMARY KEY(scope,source,native_key,native_rev), FOREIGN KEY(scope,source) REFERENCES binding(scope,id)
) STRICT;
-- statement
CREATE TRIGGER tombstone_no_downgrade BEFORE UPDATE OF reason ON tombstone
 WHEN OLD.reason='forgotten' AND NEW.reason<>'forgotten'
 BEGIN SELECT RAISE(ABORT,'forget_marker_immutable'); END;
-- statement
CREATE TRIGGER tombstone_no_replace_downgrade BEFORE INSERT ON tombstone
 WHEN NEW.reason='expired' AND EXISTS (
   SELECT 1 FROM tombstone WHERE scope=NEW.scope AND source=NEW.source
    AND native_key=NEW.native_key AND native_rev=NEW.native_rev AND reason='forgotten')
 BEGIN SELECT RAISE(ABORT,'forget_marker_immutable'); END;
-- statement
CREATE TABLE resource_member (
 scope TEXT NOT NULL, resource_id TEXT NOT NULL, artifact TEXT NOT NULL,
 relation TEXT NOT NULL, basis TEXT, PRIMARY KEY(scope,resource_id,artifact,relation),
 FOREIGN KEY(scope,artifact) REFERENCES artifact(scope,id) ON DELETE CASCADE,
 FOREIGN KEY(scope,basis) REFERENCES artifact(scope,id) ON DELETE CASCADE
) STRICT;
-- statement
CREATE TABLE owner_version (
 scope TEXT NOT NULL, subject TEXT NOT NULL, rev INTEGER NOT NULL CHECK(rev>0),
 artifact TEXT NOT NULL, target TEXT, status TEXT NOT NULL,
 PRIMARY KEY(scope,subject,rev), UNIQUE(scope,artifact),
 FOREIGN KEY(scope,artifact) REFERENCES artifact(scope,id) ON DELETE CASCADE,
 FOREIGN KEY(scope,target) REFERENCES artifact(scope,id)
) STRICT;
-- statement
CREATE TABLE input (
 scope TEXT NOT NULL, consumer TEXT NOT NULL, original TEXT NOT NULL,
 PRIMARY KEY(scope,consumer,original), FOREIGN KEY(scope,consumer) REFERENCES artifact(scope,id) ON DELETE CASCADE,
 FOREIGN KEY(scope,original) REFERENCES artifact(scope,id)
) STRICT;
-- statement
CREATE INDEX reverse_inputs ON input(scope,original,consumer);
-- statement
CREATE TRIGGER input_order BEFORE INSERT ON input
 WHEN (SELECT ord FROM artifact WHERE scope=NEW.scope AND id=NEW.original)>=
      (SELECT ord FROM artifact WHERE scope=NEW.scope AND id=NEW.consumer)
 BEGIN SELECT RAISE(ABORT,'input_order'); END;
-- statement
CREATE TRIGGER input_immutable BEFORE UPDATE ON input BEGIN SELECT RAISE(ABORT,'immutable_input'); END;
-- statement
CREATE TABLE support (
 scope TEXT NOT NULL, consumer TEXT NOT NULL, claim TEXT NOT NULL, original TEXT NOT NULL, part TEXT NOT NULL,
 lo INTEGER NOT NULL CHECK(lo>=0), hi INTEGER NOT NULL CHECK(hi>lo),
 PRIMARY KEY(scope,consumer,claim,original,part,lo,hi),
 FOREIGN KEY(scope,consumer,original) REFERENCES input(scope,consumer,original) ON DELETE CASCADE,
 FOREIGN KEY(scope,original,part) REFERENCES part(scope,artifact,key)
) STRICT;
-- statement
CREATE TRIGGER support_bounds BEFORE INSERT ON support
 WHEN NEW.hi>(SELECT length(bytes) FROM part WHERE scope=NEW.scope AND artifact=NEW.original AND key=NEW.part)
 BEGIN SELECT RAISE(ABORT,'support_bounds'); END;
-- statement
CREATE TRIGGER support_immutable BEFORE UPDATE ON support BEGIN SELECT RAISE(ABORT,'immutable_support'); END;
-- statement
CREATE TABLE stage_cursor (
 scope TEXT NOT NULL REFERENCES scope(id), stage TEXT NOT NULL, version TEXT NOT NULL,
 wanted INTEGER NOT NULL CHECK(wanted>=0), scanned INTEGER NOT NULL CHECK(scanned BETWEEN 0 AND wanted),
 PRIMARY KEY(scope,stage,version)
) STRICT;
-- statement
CREATE TABLE work (
 scope TEXT NOT NULL REFERENCES scope(id), id TEXT NOT NULL, logical_key TEXT NOT NULL,
 kind TEXT NOT NULL, store_id TEXT NOT NULL, gate_epoch INTEGER NOT NULL, scope_epoch INTEGER NOT NULL,
 config_rev INTEGER NOT NULL, target TEXT, manifest TEXT, result TEXT, job_id INTEGER,
 state TEXT NOT NULL CHECK(state IN ('queued','accepted','skipped','failed','invalidated')),
 CHECK((state='accepted')=(result IS NOT NULL)),
 PRIMARY KEY(scope,id), UNIQUE(scope,logical_key),
 FOREIGN KEY(scope,target) REFERENCES artifact(scope,id),
 FOREIGN KEY(scope,manifest) REFERENCES artifact(scope,id),
 FOREIGN KEY(scope,result) REFERENCES artifact(scope,id)
) STRICT;
-- statement
CREATE INDEX work_manifest ON work(scope,manifest);
-- statement
CREATE TABLE attempt (
 scope TEXT NOT NULL, id TEXT NOT NULL, work_id TEXT NOT NULL, job_id INTEGER,
 state TEXT NOT NULL CHECK(state IN ('prepared','issued','completed','unknown','abandoned')),
 outcome TEXT, started_us INTEGER NOT NULL, ended_us INTEGER,
 PRIMARY KEY(scope,id), FOREIGN KEY(scope,work_id) REFERENCES work(scope,id) ON DELETE CASCADE
) STRICT;
-- statement
CREATE UNIQUE INDEX attempt_work_identity ON attempt(scope,work_id,id);
-- statement
-- Non-content physical provider fence. This must outlive evidence deletion.
CREATE TABLE model_execution (
 singleton INTEGER PRIMARY KEY CHECK(singleton=1), operation TEXT NOT NULL,
 route TEXT NOT NULL, issued_us INTEGER NOT NULL
) STRICT;
-- statement
CREATE TABLE active_attempt (
 scope TEXT NOT NULL, work_id TEXT NOT NULL, attempt_id TEXT NOT NULL,
 PRIMARY KEY(scope,work_id),
 FOREIGN KEY(scope,work_id,attempt_id) REFERENCES attempt(scope,work_id,id) ON DELETE CASCADE
) STRICT;
-- statement
CREATE UNIQUE INDEX accepted_once ON attempt(scope,work_id) WHERE outcome='accepted';
-- statement
CREATE TABLE generation (
 scope TEXT NOT NULL REFERENCES scope(id), id TEXT NOT NULL, engine TEXT NOT NULL,
 fingerprint TEXT NOT NULL, scope_epoch INTEGER NOT NULL, partition_id TEXT NOT NULL, cut INTEGER NOT NULL CHECK(cut>=0),
 state TEXT NOT NULL CHECK(state IN ('building','ready','dirty','retiring','retired')),
 selected INTEGER NOT NULL CHECK(selected IN (0,1)), PRIMARY KEY(scope,id), CHECK(selected=0 OR state='ready')
) STRICT;
-- statement
CREATE UNIQUE INDEX selected_generation ON generation(scope,engine,partition_id) WHERE selected=1;
-- statement
CREATE TABLE feed (
 scope TEXT NOT NULL, generation TEXT NOT NULL, seq INTEGER NOT NULL CHECK(seq>0),
 selection_key TEXT NOT NULL, artifact TEXT, external_id TEXT, operation TEXT,
 state TEXT NOT NULL CHECK(state IN ('pending','issued','applied','unknown','withdrawn')),
 CHECK(state='withdrawn' OR (artifact IS NOT NULL AND external_id IS NOT NULL)),
 PRIMARY KEY(scope,generation,seq), UNIQUE(scope,generation,external_id),
 FOREIGN KEY(scope,generation) REFERENCES generation(scope,id),
 FOREIGN KEY(scope,artifact) REFERENCES artifact(scope,id)
) STRICT;
-- statement
CREATE INDEX feed_selection ON feed(scope,selection_key,generation,seq);
-- statement
CREATE TABLE selection_state (
 scope TEXT NOT NULL REFERENCES scope(id), selection_key TEXT NOT NULL,
 revision INTEGER NOT NULL CHECK(revision>0), artifact TEXT NOT NULL,
 state TEXT NOT NULL CHECK(state IN ('current','superseded','retracted')),
 decision_artifact TEXT NOT NULL, decision_ord INTEGER NOT NULL CHECK(decision_ord>0),
 PRIMARY KEY(scope,selection_key,revision), UNIQUE(scope,artifact),
 FOREIGN KEY(scope,artifact) REFERENCES artifact(scope,id),
 FOREIGN KEY(scope,decision_artifact) REFERENCES artifact(scope,id)
) STRICT;
-- statement
CREATE UNIQUE INDEX selection_current ON selection_state(scope,selection_key) WHERE state='current';
-- statement
CREATE TABLE generation_use (
 scope TEXT NOT NULL, consumer TEXT NOT NULL, generation TEXT NOT NULL, cut INTEGER NOT NULL,
 PRIMARY KEY(scope,consumer,generation), FOREIGN KEY(scope,consumer) REFERENCES artifact(scope,id) ON DELETE CASCADE,
 FOREIGN KEY(scope,generation) REFERENCES generation(scope,id)
) STRICT;
-- statement
CREATE TABLE working_head (
 scope TEXT PRIMARY KEY REFERENCES scope(id),
 measured TEXT, interpreted TEXT,
 measured_through INTEGER NOT NULL DEFAULT 0 CHECK(measured_through>=0),
 interpreted_through INTEGER NOT NULL DEFAULT 0 CHECK(interpreted_through BETWEEN 0 AND measured_through),
 revision INTEGER NOT NULL DEFAULT 0 CHECK(revision>=0),
 FOREIGN KEY(scope,measured) REFERENCES artifact(scope,id),
 FOREIGN KEY(scope,interpreted) REFERENCES artifact(scope,id),
 CHECK((measured IS NULL)=(measured_through=0)),
 CHECK((interpreted IS NULL)=(interpreted_through=0))
) STRICT;
-- statement
CREATE TABLE episode_version (
 scope TEXT NOT NULL, episode TEXT NOT NULL, artifact TEXT NOT NULL,
 PRIMARY KEY(scope,artifact),
 FOREIGN KEY(scope,artifact) REFERENCES artifact(scope,id) ON DELETE CASCADE
) STRICT;
-- statement
CREATE INDEX episode_versions ON episode_version(scope,episode);
-- statement
-- Primary demand survives discovery wake loss and is independent of scan size.
CREATE TABLE context_demand (
 scope TEXT NOT NULL, original_ord INTEGER NOT NULL, original TEXT NOT NULL,
 PRIMARY KEY(scope,original_ord), UNIQUE(scope,original),
 FOREIGN KEY(scope,original) REFERENCES artifact(scope,id) ON DELETE CASCADE
) STRICT;
-- statement
CREATE TRIGGER context_demand_insert BEFORE INSERT ON context_demand
 WHEN NOT EXISTS(SELECT 1 FROM artifact a WHERE a.scope=NEW.scope AND a.id=NEW.original
   AND a.ord=NEW.original_ord AND a.origin='observed')
 BEGIN SELECT RAISE(ABORT,'context_demand_order'); END;
-- statement
CREATE TABLE interpretation_unit (
 scope TEXT NOT NULL REFERENCES scope(id), unit_ord INTEGER NOT NULL CHECK(unit_ord>0),
 first_ord INTEGER NOT NULL CHECK(first_ord>0), last_ord INTEGER NOT NULL CHECK(last_ord>=first_ord AND last_ord<unit_ord),
 member_count INTEGER NOT NULL CHECK(member_count>0),
 manifest TEXT, result TEXT,
 state TEXT NOT NULL CHECK(state IN ('pending','processed','partial','excluded','unavailable')),
 reason TEXT NOT NULL,
 PRIMARY KEY(scope,unit_ord),
 FOREIGN KEY(scope,manifest) REFERENCES artifact(scope,id),
 FOREIGN KEY(scope,result) REFERENCES artifact(scope,id),
 CHECK((state IN ('processed','partial'))=(result IS NOT NULL)),
 CHECK(state NOT IN ('pending','processed','partial') OR manifest IS NOT NULL)
) STRICT;
-- statement
CREATE INDEX interpretation_pending ON interpretation_unit(scope,state,(reason='attempt_failed'),unit_ord);
-- statement
CREATE TRIGGER interpretation_unit_insert BEFORE INSERT ON interpretation_unit
 WHEN (NEW.manifest IS NOT NULL AND
       (SELECT ord FROM artifact WHERE scope=NEW.scope AND id=NEW.manifest) IS NOT NEW.unit_ord)
   OR (NEW.result IS NOT NULL AND
       (SELECT ord FROM artifact WHERE scope=NEW.scope AND id=NEW.result)<=NEW.unit_ord)
 BEGIN SELECT RAISE(ABORT,'interpretation_unit_order'); END;
-- statement
CREATE TRIGGER interpretation_unit_update BEFORE UPDATE ON interpretation_unit
 WHEN NEW.scope<>OLD.scope OR NEW.unit_ord<>OLD.unit_ord
   OR NEW.first_ord<>OLD.first_ord OR NEW.last_ord<>OLD.last_ord OR NEW.member_count<>OLD.member_count
   OR (NEW.manifest IS NOT NULL AND
       (SELECT ord FROM artifact WHERE scope=NEW.scope AND id=NEW.manifest) IS NOT NEW.unit_ord)
   OR (NEW.result IS NOT NULL AND
       (SELECT ord FROM artifact WHERE scope=NEW.scope AND id=NEW.result)<=NEW.unit_ord)
 BEGIN SELECT RAISE(ABORT,'interpretation_unit_order'); END;
-- statement
CREATE TABLE interpretation_member (
 scope TEXT NOT NULL, unit_ord INTEGER NOT NULL, original_ord INTEGER NOT NULL,
 original TEXT NOT NULL, state TEXT NOT NULL CHECK(state IN ('pending','processed','partial','excluded','unavailable')),
 PRIMARY KEY(scope,unit_ord,original_ord), UNIQUE(scope,unit_ord,original),
 FOREIGN KEY(scope,unit_ord) REFERENCES interpretation_unit(scope,unit_ord) ON DELETE CASCADE,
 FOREIGN KEY(scope,original) REFERENCES artifact(scope,id) ON DELETE CASCADE
) STRICT;
-- statement
CREATE INDEX interpretation_member_original ON interpretation_member(scope,original_ord);
-- statement
CREATE TRIGGER interpretation_member_insert BEFORE INSERT ON interpretation_member
 WHEN NOT EXISTS(SELECT 1 FROM interpretation_unit u JOIN artifact a ON a.scope=u.scope
   WHERE u.scope=NEW.scope AND u.unit_ord=NEW.unit_ord AND a.id=NEW.original
   AND a.ord=NEW.original_ord AND a.origin='observed' AND a.ord BETWEEN u.first_ord AND u.last_ord)
 BEGIN SELECT RAISE(ABORT,'interpretation_member_order'); END;
-- statement
CREATE TABLE task_counter (
 scope TEXT NOT NULL REFERENCES scope(id), task TEXT NOT NULL, revision INTEGER NOT NULL CHECK(revision>0),
 PRIMARY KEY(scope,task)
) STRICT;
-- statement
CREATE TABLE task_claim_event (
 scope TEXT NOT NULL REFERENCES scope(id), task TEXT NOT NULL, claim TEXT NOT NULL, artifact TEXT NOT NULL,
 PRIMARY KEY(scope,task,claim,artifact), FOREIGN KEY(scope,artifact) REFERENCES artifact(scope,id) ON DELETE CASCADE
) STRICT;
-- statement
CREATE INDEX task_claim_event_artifact ON task_claim_event(scope,artifact);
-- statement
CREATE TABLE task_revision (
 scope TEXT NOT NULL REFERENCES scope(id), task TEXT NOT NULL,
 revision INTEGER NOT NULL CHECK(revision>0), artifact TEXT NOT NULL,
 PRIMARY KEY(scope,task,revision), UNIQUE(scope,artifact),
 FOREIGN KEY(scope,artifact) REFERENCES artifact(scope,id) ON DELETE CASCADE
) STRICT;
-- statement
CREATE TABLE current_task (
 scope TEXT NOT NULL REFERENCES scope(id),
 task TEXT NOT NULL,
 revision INTEGER NOT NULL CHECK(revision>0),
 status TEXT NOT NULL CHECK(status IN ('active','waiting','interrupted','unresolved','completed','abandoned')),
 parent_task TEXT, closure_artifact TEXT,
 PRIMARY KEY(scope,task),
 FOREIGN KEY(scope,task,revision) REFERENCES task_revision(scope,task,revision) DEFERRABLE INITIALLY DEFERRED,
 CHECK((status IN ('completed','abandoned'))=(closure_artifact IS NOT NULL)),
 FOREIGN KEY(scope,closure_artifact) REFERENCES artifact(scope,id),
 FOREIGN KEY(scope,parent_task) REFERENCES current_task(scope,task) DEFERRABLE INITIALLY DEFERRED,
 CHECK(parent_task IS NULL OR parent_task<>task)
) STRICT;
-- statement
CREATE TABLE current_task_claim (
 scope TEXT NOT NULL, task TEXT NOT NULL, claim TEXT NOT NULL,
 artifact TEXT NOT NULL,
 PRIMARY KEY(scope,task,claim),
 FOREIGN KEY(scope,task) REFERENCES current_task(scope,task) ON DELETE CASCADE,
 FOREIGN KEY(scope,artifact) REFERENCES artifact(scope,id)
) STRICT;
-- statement
CREATE INDEX current_claims_by_artifact ON current_task_claim(scope,artifact);
-- statement
CREATE TABLE task_focus (
 scope TEXT PRIMARY KEY REFERENCES scope(id), task TEXT NOT NULL, basis TEXT NOT NULL,
 FOREIGN KEY(scope,task) REFERENCES current_task(scope,task),
 FOREIGN KEY(scope,basis) REFERENCES artifact(scope,id)
) STRICT;
-- statement
CREATE TABLE task_prerequisite (
 scope TEXT NOT NULL, task TEXT NOT NULL, prerequisite TEXT NOT NULL, basis TEXT NOT NULL,
 PRIMARY KEY(scope,task,prerequisite), CHECK(task<>prerequisite),
 FOREIGN KEY(scope,task) REFERENCES current_task(scope,task),
 FOREIGN KEY(scope,prerequisite) REFERENCES current_task(scope,task),
 FOREIGN KEY(scope,basis) REFERENCES artifact(scope,id)
) STRICT;
-- statement
CREATE TABLE task_question_event (
 scope TEXT NOT NULL, task TEXT NOT NULL, question TEXT NOT NULL,
 status TEXT NOT NULL CHECK(status IN ('open','deferred','resolved')), artifact TEXT NOT NULL,
 PRIMARY KEY(scope,task,question,artifact),
 FOREIGN KEY(scope,task) REFERENCES current_task(scope,task) ON DELETE CASCADE,
 FOREIGN KEY(scope,artifact) REFERENCES artifact(scope,id) ON DELETE CASCADE
) STRICT;
-- statement
CREATE INDEX task_question_artifact ON task_question_event(scope,artifact);
-- statement
CREATE TABLE evidence_origin (
 scope TEXT NOT NULL, artifact TEXT NOT NULL, binding TEXT NOT NULL,
 origin_domain TEXT NOT NULL, first_pos INTEGER NOT NULL CHECK(first_pos>=0),
 last_pos INTEGER NOT NULL CHECK(last_pos>=first_pos),
 occurrence_key BLOB CHECK(occurrence_key IS NULL OR length(occurrence_key)=32),
 from_us INTEGER, until_us INTEGER,
 PRIMARY KEY(scope,artifact,binding,origin_domain,first_pos),
 FOREIGN KEY(scope,artifact) REFERENCES artifact(scope,id) ON DELETE CASCADE,
 FOREIGN KEY(scope,binding) REFERENCES binding(scope,id),
 CHECK(from_us IS NULL OR until_us IS NULL OR from_us<until_us)
) STRICT;
-- statement
CREATE INDEX origin_range ON evidence_origin(scope,binding,origin_domain,first_pos,last_pos);
-- statement
CREATE INDEX origin_occurrence ON evidence_origin(scope,binding,occurrence_key);
-- statement
CREATE INDEX origin_time ON evidence_origin(scope,binding,from_us,until_us);
-- statement
CREATE TABLE origin_block (
 scope TEXT NOT NULL, binding TEXT NOT NULL, id TEXT NOT NULL,
 origin_domain TEXT, first_pos INTEGER, last_pos INTEGER,
 occurrence_key BLOB CHECK(occurrence_key IS NULL OR length(occurrence_key)=32),
 from_us INTEGER, until_us INTEGER,
 PRIMARY KEY(scope,binding,id),
 FOREIGN KEY(scope,binding) REFERENCES binding(scope,id),
 CHECK((origin_domain IS NULL AND first_pos IS NULL AND last_pos IS NULL) OR
       (origin_domain IS NOT NULL AND first_pos IS NOT NULL AND last_pos IS NOT NULL AND last_pos>=first_pos AND first_pos>=0)),
 CHECK((from_us IS NULL AND until_us IS NULL) OR (from_us IS NOT NULL AND until_us IS NOT NULL AND from_us<until_us)),
 CHECK((origin_domain IS NOT NULL)+(occurrence_key IS NOT NULL)+(from_us IS NOT NULL)=1)
) STRICT;
-- statement
CREATE TABLE retention_policy (
 scope TEXT NOT NULL REFERENCES scope(id), class TEXT NOT NULL,
 revision INTEGER NOT NULL CHECK(revision>0),
 ttl_us INTEGER CHECK(ttl_us IS NULL), byte_budget INTEGER NOT NULL CHECK(byte_budget>0),
 cap_mode TEXT NOT NULL CHECK(cap_mode IN ('pause','rolling')),
 used_bytes INTEGER NOT NULL DEFAULT 0 CHECK(used_bytes>=0),
 item_count INTEGER NOT NULL DEFAULT 0 CHECK(item_count>=0),
 PRIMARY KEY(scope,class)
) STRICT;
-- statement
CREATE TABLE retention_entry (
 scope TEXT NOT NULL, artifact TEXT NOT NULL, class TEXT NOT NULL,
 policy_revision INTEGER NOT NULL CHECK(policy_revision>0),
 expires_us INTEGER CHECK(expires_us IS NULL), pinned INTEGER NOT NULL CHECK(pinned IN (0,1)),
 bytes INTEGER NOT NULL CHECK(bytes>=0),
 PRIMARY KEY(scope,artifact),
 FOREIGN KEY(scope,artifact) REFERENCES artifact(scope,id) ON DELETE CASCADE,
 FOREIGN KEY(scope,class) REFERENCES retention_policy(scope,class)
) STRICT;
-- statement
CREATE TRIGGER retention_add AFTER INSERT ON retention_entry
BEGIN
 UPDATE retention_policy SET used_bytes=used_bytes+NEW.bytes,item_count=item_count+1
 WHERE scope=NEW.scope AND class=NEW.class;
END;
-- statement
CREATE TRIGGER retention_remove AFTER DELETE ON retention_entry
BEGIN
 UPDATE retention_policy SET used_bytes=used_bytes-OLD.bytes,item_count=item_count-1
 WHERE scope=OLD.scope AND class=OLD.class;
END;
-- statement
CREATE TRIGGER retention_identity BEFORE UPDATE OF scope,artifact,class,bytes ON retention_entry
BEGIN
 SELECT RAISE(ABORT,'immutable_retention_entry');
END;
-- statement
CREATE INDEX retention_due ON retention_entry(scope,expires_us,artifact) WHERE pinned=0 AND expires_us IS NOT NULL;
-- statement
CREATE TABLE operation (
 id TEXT PRIMARY KEY, kind TEXT NOT NULL, scope TEXT REFERENCES scope(id), owner_key BLOB NOT NULL,
 digest BLOB, phase TEXT NOT NULL, guard_next TEXT, payload BLOB, result_ref TEXT, updated_us INTEGER NOT NULL
) STRICT;
-- statement
CREATE TABLE restriction_target (
 operation TEXT NOT NULL REFERENCES operation(id) ON DELETE CASCADE,
 ord INTEGER NOT NULL, artifact TEXT NOT NULL, source TEXT,
 PRIMARY KEY(operation,ord), UNIQUE(operation,artifact)
) STRICT;
-- statement
CREATE INDEX owner_target ON owner_version(scope,target,artifact) WHERE target IS NOT NULL;
-- statement
CREATE INDEX feed_artifact ON feed(scope,artifact,generation) WHERE artifact IS NOT NULL;
-- statement
CREATE INDEX generation_consumers ON generation_use(scope,generation,consumer);
-- statement
CREATE VIEW dependency_edge(scope,original,consumer) AS
SELECT scope,original,consumer FROM input
UNION ALL SELECT scope,target,artifact FROM owner_version WHERE target IS NOT NULL
UNION ALL SELECT f.scope,f.artifact,u.consumer FROM feed f
JOIN generation_use u ON u.scope=f.scope AND u.generation=f.generation WHERE f.artifact IS NOT NULL;
-- statement
CREATE VIRTUAL TABLE search_fts USING fts5(scope UNINDEXED,artifact UNINDEXED,part UNINDEXED,body,tokenize='unicode61');
