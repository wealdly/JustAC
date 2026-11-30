# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# Research question registry validity and offline capture scoring.
import os
import sys
import tempfile
from pathlib import Path

from lupa.lua51 import LuaRuntime

sys.path.insert(0, str(Path(__file__).resolve().parent))
import analyze_probe as ap  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
QUESTIONS = ROOT / "Debug" / "Research" / "Questions.lua"


def registry():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        DebugCommands = {_Capture={ProbeLogEmit=function() end}}
        LibStub = function() return DebugCommands end
    """)
    lua.execute(QUESTIONS.read_text(encoding="utf-8"))
    dc = lua.globals().DebugCommands

    def plain(value):
        if hasattr(value, "items"):
            items = dict(value.items())
            if items and all(isinstance(k, int) for k in items):
                return [plain(items[i]) for i in range(1, len(items) + 1)]
            return {k: plain(v) for k, v in items.items()}
        return value

    return plain(dc.RESEARCH_QUESTIONS), plain(dc.RESEARCH_CORE_KEYS)


def test_registry_is_valid():
    questions, core = registry()
    ids = [q["id"] for q in questions]
    assert len(ids) == len(set(ids)), "question ids are unique"
    audit_rows = {"dot": "DOT "}
    for q in questions:
        assert q.get("title"), q["id"]
        if q.get("needs"):
            assert not q.get("controls"), f"{q['id']}: uninstrumented questions define no controls"
            continue
        keys = set(q["keys"]) | set(core)
        marks = set(q.get("marks", []))
        rows = {audit_rows[name] for name in q.get("audit", [])}
        if q.get("rows"):
            rows.add("EVIDENCE ")
            rows |= {"EVIDENCE " + kind + " " for kind in q["rows"]}
        controls = q["controls"]
        assert any(not c.get("optional") for c in controls), f"{q['id']}: needs a required control"
        names = [c["name"] for c in controls] + [c["name"] for c in q.get("checks", [])]
        assert len(names) == len(set(names)), f"{q['id']}: control/check names are unique"
        for c in controls:
            subjects = [field for field in ("key", "row", "mark") if c.get(field)]
            assert len(subjects) == 1, f"{q['id']}.{c['name']}: exactly one of key/row/mark"
            if c.get("key"):
                assert c["key"] in keys, f"{q['id']}.{c['name']}: key not captured"
                assert c.get("has") or c.get("lacks"), f"{q['id']}.{c['name']}: needs a state"
            if c.get("row"):
                assert c["row"] in rows, f"{q['id']}.{c['name']}: row needs its audit sampler"
            if c.get("mark"):
                assert c["mark"] in marks, f"{q['id']}.{c['name']}: mark not declared"
            assert c.get("epoch") in (None, "same", "changed")
        for check in q.get("checks", []):
            assert check["kind"] in ap.CHECKS, f"{q['id']}.{check['name']}: unknown kind"
            for field in ("key", "otherKey", "firstKey"):
                if check.get(field):
                    assert check[field] in keys, f"{q['id']}.{check['name']}: {field} not captured"
            if check.get("row"):
                assert check["row"] in rows, f"{q['id']}.{check['name']}: row needs its audit sampler"
            if check.get("triggerRow"):
                assert check["kind"] == "afterMark", f"{q['id']}.{check['name']}: triggerRow is for afterMark"
                assert not check.get("mark"), f"{q['id']}.{check['name']}: a mark or a trigger row, not both"
                assert check["triggerRow"] in rows, f"{q['id']}.{check['name']}: trigger row needs its sampler"
            for label in [check.get("mark")] + list(check.get("resetMarks", [])):
                if label:
                    assert label in marks, f"{q['id']}.{check['name']}: mark not declared"
            assert check.get("severity") in (None, "contradiction", "suspicious")
            assert check.get("scope") in (None, "combat"), f"{q['id']}.{check['name']}: unknown scope"
            if check.get("scope"):
                assert check["kind"] == "afterMark", f"{q['id']}.{check['name']}: scope is for marks"
        for label in marks:
            assert label == label.lower() and " " not in label and len(label) <= 40


def saved_variables(rows, dropped=0):
    escaped = [row.replace("\\", "\\\\").replace('"', '\\"') for row in rows]
    body = "\n".join(f'"{row}", -- [{i}]' for i, row in enumerate(escaped, 1))
    text = ("JustACGlobal = {\n" + '["probeLog"] = {\n' + body + "\n},\n"
            + f'["probeLogDropped"] = {dropped},\n' + "}\n")
    handle = tempfile.NamedTemporaryFile("w", suffix=".lua", delete=False, encoding="utf-8")
    handle.write(text)
    handle.close()
    return handle.name


HEADER = ("QUESTION DEF session=S1 q=t title=Test keys=queueContext,health rows= audit= marks=heal,cc\n"
          "QUESTION CONTROL session=S1 q=t name=enter key=queueContext prevHas=execute=false has=execute=true combat=true\n"
          "QUESTION CONTROL session=S1 q=t name=swap key=queueContext prevHas=execute=true has=execute=false epoch=changed repeats=1\n"
          "QUESTION CONTROL session=S1 q=t name=healMark mark=heal repeats=1 optional=true\n"
          "QUESTION CONTROL session=S1 q=t name=space key=health lacks=x%20y repeats=1\n"
          "QUESTION CHECK session=S1 q=t name=latch kind=latch key=queueContext on=execute=true off=execute=false resetMarks=heal combat=true severity=contradiction\n"
          "QUESTION CHECK session=S1 q=t name=implies kind=implies key=queueContext has=execute=true otherKey=health forbid=high severity=contradiction\n"
          "QUESTION CHECK session=S1 q=t name=before kind=before firstKey=health firstHas=low key=queueContext has=execute=true\n"
          "QUESTION CHECK session=S1 q=t name=share kind=share key=health has=low combat=true\n"
          "QUESTION CHECK session=S1 q=t name=after kind=afterMark mark=cc key=health has=low within=2\n"
          "QUESTION CHECK session=S1 q=t name=tally kind=tally row=DOT%20 field=source").splitlines()


def sample(t, epoch, **keys):
    rows = [f"DIAG session=S1 sample=1 elapsed={t:.2f} t={t:.3f} epoch={epoch} SAMPLE pull=1"]
    rows += [f"  {key}={value}" for key, value in keys.items()]
    return rows


def capture(body, stop=True):
    rows = ["older row", "DIAGNOSTICS START session=S1 t=0.000 question=t limit=1200",
            "DIAGNOSTICS KEYS session=S1 keys=combat,queueContext,health,probeCost"] + HEADER + body
    if stop:
        rows.append("DIAGNOSTICS STOP session=S1 samples=1 changes=1 pulls=1 failures=0 t=99.000 marks=1")
    return rows


def score(body, stop=True):
    path = saved_variables(capture(body, stop), dropped=7)
    try:
        rows, dropped = ap.read_saved_variables(path)
    finally:
        os.unlink(path)
    assert dropped == 7
    sessions = ap.split_sessions(rows)
    assert [s.id for s in sessions] == ["S1"] and sessions[0].question == "t"
    result = ap.analyze_session(sessions[0])
    assert result["definitions"] == "capture" and result["stopped"] == stop
    question = result["questions"][0]
    return question, {c["name"]: c for c in question["controls"]}, {c["name"]: c for c in question["checks"]}


def test_clean_capture_meets_controls():
    body = []
    body += sample(1, 1, combat="plain:true", queueContext="plain:execute=false", health="plain:high")
    body += sample(2, 1, health="plain:low")
    body += sample(3, 1, queueContext="plain:execute=true")
    body += sample(4, 2, queueContext="plain:execute=false", health="plain:high")
    body += sample(5, 2, health="plain:low")
    body += sample(6, 2, queueContext="plain:execute=true")
    body += ["MARK session=S1 t=6.500 epoch=2 combat=true label=cc"]
    body += sample(7, 2, health='plain:low "quoted" \\ path')
    body += ["DOT 7.5 1130 active=true source=cooldown-manager", "DOT 7.6 1130 active=false source=estimate"]
    question, controls, checks = score(body)
    assert controls["enter"]["count"] == 2
    assert controls["swap"]["count"] == 1, "a release on a new target is a swap, not a contradiction"
    assert controls["space"]["count"] == 1, "percent-encoded spaces decode"
    assert checks["latch"]["contradictions"] == 0
    assert checks["implies"]["contradictions"] == 0
    assert checks["before"]["findings"] == 0
    assert checks["after"]["already"] == 1, "a state present at the mark is reported, not a hit"
    assert checks["tally"]["counts"] == {"cooldown-manager": 1, "estimate": 1}
    assert 0.5 < checks["share"]["share"] < 0.9
    assert question["verdict"] == "CONTROLS MET"


def test_implies_allows_for_late_reads():
    """A probe over its budget reads keys late: an implies contradiction shorter than the
    lateness recorded for that stretch is transient, a longer one still counts."""
    def cost(t, late, window=60):
        return [f"DIAG session=S1 sample=1 elapsed={t:.2f} t={t:.3f} epoch=1 SAMPLE pull=1",
                f"  probeCost=plain:window={window} avgMsPerSec=3.0 maxLateSec={late} deferred=9"]

    def implies(rows):
        _, _, checks = score(rows, stop=False)
        return checks["implies"]

    def body(late, hold=2, epochs=None):
        """Execute with high health seen at `hold` samples a second apart (a sample row precedes
        its keys), then low health: the disagreement spans hold - 1 seconds."""
        rows = sample(1, 1, combat="plain:true", queueContext="plain:execute=false", health="plain:high")
        rows += sample(2, 1, queueContext="plain:execute=true")
        for t in range(3, 2 + hold):
            rows += sample(t, epochs[t] if epochs else 1, combat="plain:true")
        rows += sample(2 + hold, 1, health="plain:low")
        # A sample row precedes its keys: the next one sees the low health.
        rows += sample(3 + hold, 1, combat="plain:true")
        return rows + (cost(60, late) if late is not None else [])

    check = implies(body(None))
    assert check["contradictions"] == 1 and check["transient"] == 0 and "lateness" not in check, \
        "no lateness recorded: two samples of execute with high health, as before"
    check = implies(body("0.0"))
    assert check["contradictions"] == 1 and "lateness" not in check, "on time: unchanged"
    check = implies(body("4.5"))
    assert check["contradictions"] == 0 and check["transient"] == 1, \
        "reads up to 4.5s late: a 1s disagreement is the health key not read yet"
    assert check["lateness"] == 4.5
    assert "reads ran up to 4.5s late" in ap._format_check(check)
    assert implies(body("4.5", hold=8))["contradictions"] == 1, "it outlasted the lateness: a contradiction"
    assert implies(body("1.0", hold=3))["contradictions"] == 1, "two seconds against one: a contradiction"
    assert implies(body("2.0", hold=3))["contradictions"] == 0, "the rounded lateness itself is not outlasted"

    # Lateness belongs to its own cost window: a spike ten minutes later hides nothing here.
    spike = body(None, hold=8) + cost(60, "0.0") + cost(660, "45.0")
    assert implies(spike)["contradictions"] == 1, "a later window's lateness does not reach back"
    # After the last reported window the session's worst stands in.
    tail = cost(0.5, "45.0", window=0) + body(None, hold=8)
    assert implies(tail)["contradictions"] == 0, "unreported tail: judged against the session's worst"

    # A streak that is still open when the capture ends is reported, not dropped.
    rows = sample(1, 1, combat="plain:true", queueContext="plain:execute=false", health="plain:high")
    rows += sample(2, 1, queueContext="plain:execute=true") + sample(3, 1, combat="plain:true")
    rows += cost(3.5, "4.5", window=3) + sample(4, 1, combat="plain:true")
    check = implies(rows)
    assert check["contradictions"] == 0 and check["transient"] == 1, "open at the end: transient"
    # A new target mid-streak closes it: one sample on the old target is transient.
    rows = sample(1, 1, combat="plain:true", queueContext="plain:execute=false", health="plain:high")
    rows += sample(2, 1, queueContext="plain:execute=true") + sample(3, 1, combat="plain:true")
    rows += sample(4, 2, combat="plain:true") + sample(5, 2, combat="plain:true")
    rows += sample(6, 2, health="plain:low") + sample(7, 2, combat="plain:true")
    check = implies(rows)
    assert check["contradictions"] == 1 and check["transient"] == 1, \
        "the new target's two samples count; the old target's single sample is transient"
    # A damaged lateness field is ignored, never a crash.
    assert implies(body(None) + cost(60, "4.5."))["contradictions"] in (0, 1)
    assert implies(body(None) + cost(60, "."))["contradictions"] == 1


def test_contradictions_and_reset_marks():
    body = []
    body += sample(1, 1, combat="plain:true", queueContext="plain:execute=false", health="plain:high")
    body += sample(2, 1, queueContext="plain:execute=true")
    body += sample(3, 1, health="plain:low")
    body += sample(4, 1, queueContext="plain:execute=false")
    body += sample(5, 1, queueContext="plain:execute=true", health="plain:high")
    body += sample(6, 1, combat="plain:true")
    body += ["MARK session=S1 t=6.500 epoch=1 combat=true label=heal"]
    body += sample(7, 1, queueContext="plain:execute=false")
    body += ["MARK session=S1 t=8.000 epoch=1 combat=true label=cc"]
    body += sample(9, 1, health="plain:low")
    body += ["MARK session=S1 t=20.000 epoch=1 combat=true label=cc"]
    question, controls, checks = score(body, stop=False)
    assert checks["latch"]["contradictions"] == 1, "only the unmarked release on one target counts"
    assert checks["implies"]["contradictions"] == 1, "high health persisting with execute is contradictory"
    assert checks["implies"]["transient"] == 1, "execute before the health key updates is transient"
    assert checks["before"]["findings"] == 1
    assert checks["after"]["hits"] == 1 and checks["after"]["already"] == 1
    assert controls["healMark"]["count"] == 1
    assert question["verdict"] == "CONTRADICTED"


def test_combat_exit_releases_latches():
    body = []
    body += sample(1, 1, combat="plain:true", queueContext="plain:execute=false", health="plain:low")
    body += sample(2, 1, queueContext="plain:execute=true")
    body += sample(3, 1, combat="plain:false")
    body += sample(4, 1, queueContext="plain:execute=false")
    question, controls, checks = score(body)
    assert checks["latch"]["contradictions"] == 0, "evade/reset outside combat is not a contradiction"
    assert question["verdict"] == "INCOMPLETE"


def test_legacy_capture_uses_registry():
    rows = [
        "DIAG session=20261115-123354-1 sample=1 elapsed=1.00 BASELINE pull=0",
        "  combat=plain:true",
        "  queueContext=plain:simc=st enemies=1 outOfMelee=false dying=false execute=true pick=nil",
        "  signal.targetEpoch=plain:4",
        "  GetPlayerAuraBySpellID = nil",
        "DIAG session=20261115-123354-1 sample=2 elapsed=2.00 SAMPLE pull=0",
        "  queueContext=plain:simc=st enemies=1 outOfMelee=false dying=false execute=false pick=nil",
        "  signal.targetEpoch=plain:5",
    ]
    session = ap.split_sessions(rows)[0]
    events = ap.build_timeline(session)
    keys = [(e[2], e[3]) for e in events if e[0] == "key"]
    assert (4, "queueContext") in keys and (5, "queueContext") in keys, "epoch applies to the whole sample"
    assert not any(e[0] == "key" and "GetPlayerAura" in e[3] for e in events)
    result = ap.analyze_session(session, "execute", ap.registry_definitions)
    assert result["definitions"].startswith("registry")
    question = result["questions"][0]
    swap = next(c for c in question["controls"] if c["name"] == "swapReset")
    assert swap["count"] == 1
    report = {"client": "x", "path": __file__, "dropped": 0, "modified": "now", "baseline": None,
              "sessions": [result]}
    text = ap.format_summary(report, details=True)
    assert "WARNING: no STOP row" in text and "no baseline yet" in text and "control swapReset" in text


def test_release_explained_by_target_cast():
    rows = ["DIAGNOSTICS START session=S2 t=0.000 question=all mode=general limit=1200",
            "DIAGNOSTICS KEYS session=S2 keys=combat,queueContext",
            "QUESTION DEF session=S2 q=x title=X keys=queueContext rows= audit= marks=",
            "QUESTION CONTROL session=S2 q=x name=c key=queueContext has=execute=true repeats=1",
            "QUESTION CHECK session=S2 q=x name=latch kind=latch key=queueContext on=execute=true"
            " off=execute=false explainRow=SIGNAL%20UNIT_SPELLCAST_STOP within=3 combat=true"
            " severity=contradiction",
            "DIAG session=S2 sample=1 elapsed=0 t=100.000 epoch=1 BASELINE pull=1",
            "  combat=plain:true", "  queueContext=plain:execute=true",
            "SIGNAL UNIT_SPELLCAST_STOP t=101.500 epoch=1 arg4=plain:x",
            "DIAG session=S2 sample=2 elapsed=2 t=102.000 epoch=1 SAMPLE pull=1",
            "  queueContext=plain:execute=false",
            "DIAG session=S2 sample=3 elapsed=3 t=103.000 epoch=1 SAMPLE pull=1",
            "  queueContext=plain:execute=true",
            "DIAG session=S2 sample=4 elapsed=9 t=109.000 epoch=1 SAMPLE pull=1",
            "  queueContext=plain:execute=false",
            "DIAGNOSTICS STOP session=S2 samples=4 changes=4 pulls=1 failures=0 t=110.000 marks=0"]
    result = ap.analyze_session(ap.split_sessions(rows)[0])
    latch = result["questions"][0]["checks"][0]
    assert latch["explained"] == 1, "a completed target cast just before the release explains it"
    assert latch["contradictions"] == 1, "a release with no nearby evidence still contradicts"
    assert result["mode"] == "general" and result["fingerprint"]["complete"]


def general_capture(session_id, combat_values, ooc_value="plain:plain:true", extra_key=True, failures=0,
                    baseline=True, listed=None, keys_row=True):
    listed = extra_key if listed is None else listed
    rows = [f"DIAGNOSTICS START session={session_id} t=0.000 question=all mode=general limit=1200"]
    if keys_row:
        rows.append(f"DIAGNOSTICS KEYS session={session_id} keys=combat,build,probe" + (",extra" if listed else ""))
    tag = "BASELINE" if baseline else "SAMPLE"
    rows += [f"DIAG session={session_id} sample=1 elapsed=0 t=0.000 epoch=0 {tag} pull=0",
             "  combat=plain:false", "  build=plain:1.0", f"  probe={ooc_value}"]
    if extra_key:
        rows.append("  extra=plain:on")
    t = 0
    for index, value in enumerate(combat_values):
        t += 20
        rows += [f"DIAG session={session_id} sample={index + 2} elapsed={t} t={t}.000 epoch=1 SAMPLE pull=1"]
        if index == 0:
            rows.append("  combat=plain:true")
        rows.append(f"  probe={value}")
    rows += [f"DIAG session={session_id} sample=99 elapsed={t + 20} t={t + 20}.000 epoch=1 SAMPLE pull=1",
             "  combat=plain:false",
             f"DIAGNOSTICS STOP session={session_id} samples=9 changes=9 pulls=1 failures={failures}"
             f" t={t + 30}.000 marks=0"]
    return rows


def test_fingerprint_classes():
    assert ap.value_classes("plain:plain:true") == {"plain", "inner:plain"}
    assert ap.value_classes("plain:unknown:nil input") == {"plain", "inner:unknown"}
    assert ap.value_classes("secret:<secret>") == {"secret"}
    fields = ap.field_statuses("plain:plain:cast notInterruptible{raw=secret:<secret> bridge=plain:false}"
                               " fullControl{plain:raw=plain:true} actual=plain:true")
    assert ("notInterruptible.raw", "secret") in fields and ("notInterruptible.bridge", "plain") in fields
    assert ("fullControl", "plain") in fields and ("actual", "plain") in fields
    assert ("raw", "secret") not in fields, "braced fields are qualified by their parent"
    assert ap.row_kind("EVIDENCE range session=x") == "EVIDENCE range"
    assert ap.row_kind("12.5 AURAINST epoch=1") == "AURAINST"
    assert ap.row_kind("DOT 12.0 target -> none") == "DOT"


def test_compare_detects_behavior_changes():
    def fp(rows):
        return ap.analyze_session(ap.split_sessions(rows)[0])["fingerprint"]

    base = fp(general_capture("B", ["plain:plain:x raw=plain:true", "plain:plain:y raw=plain:false"]))
    assert base["context"]["combatSeconds"] >= 30 and base["complete"]
    same = ap.compare(base, fp(general_capture("C", ["plain:plain:y raw=plain:false"] * 2)))
    assert not [item for item in same if item[0] != "INFO"], same
    secret = ap.compare(base, fp(general_capture("D", ["secret:<secret>", "plain:plain:y raw=secret:<secret>"])))
    texts = [f"{level} {text}" for level, text in secret]
    assert any(t.startswith("CHANGED probe [combat]: now reads secret") for t in texts), texts
    assert any(t.startswith("CHANGED probe [combat] raw: now secret") for t in texts), texts
    assert any(t.startswith("LOST probe [combat] raw: no plain") for t in texts), texts
    assert secret[0][0] == "CHANGED", "most significant differences come first"
    missing = ap.compare(base, fp(general_capture("E", ["plain:plain:y"] * 2, extra_key=False)))
    assert ("LOST", "extra: no longer recorded") in missing
    evicted = ap.compare(base, fp(general_capture("F", ["plain:plain:y"] * 2, extra_key=False, baseline=False,
                                                  listed=True)))
    assert ("LOST", "extra: no longer recorded") not in evicted, "evicted keys are not reported as lost"
    quiet = ap.compare(base, fp(general_capture("G", ["secret:<secret>"])))
    assert not any(level == "CHANGED" and "[combat]" in text for level, text in quiet), \
        "too little combat to compare combat behavior"
    failing = ap.compare(base, fp(general_capture("H", ["plain:plain:y"] * 2, failures=2)))
    assert ("CHANGED", "sampler read failures: 0 -> 2") in failing


def test_baseline_accept_and_compare_end_to_end():
    import contextlib
    import io
    work = tempfile.mkdtemp()
    first = saved_variables(general_capture("20261116-100000-1", ["plain:plain:x raw=plain:true"] * 2))
    unstopped = saved_variables(general_capture("20261116-110000-1", ["plain:plain:x"] * 2)[:-1])
    second = saved_variables(general_capture("20261116-120000-1", ["secret:<secret>"] * 2))
    try:
        def run(*args):
            buffer = io.StringIO()
            with contextlib.redirect_stdout(buffer):
                assert ap.main(list(args) + ["--baseline-dir", work]) == 0
            return buffer.getvalue()

        out = run(first)
        assert "no baseline yet" in out
        out = run(unstopped, "--accept")
        assert "refused: the session has no STOP row" in out
        assert not os.path.exists(ap.baseline_path(work, "custom"))
        out = run(first, "--accept")
        assert ap.baseline_path(work, "custom") in out
        out = run(first)
        assert "compared with baseline" not in out, "a session is not compared with itself"
        out = run(second)
        assert "compared with baseline 20261116-100000-1" in out
        assert "CHANGED  probe [combat]: now reads secret" in out
        run(second, "--accept")
        assert os.path.exists(os.path.join(work, "custom.prev.json")), "the replaced baseline is kept"
        assert ap.load_baseline(work, "custom")["session"] == "20261116-120000-1"
    finally:
        for path in (first, unstopped, second):
            os.unlink(path)


def test_followed_by_independent_evidence():
    rows = ["DIAGNOSTICS START session=S3 t=0.000 question=all mode=general limit=1200",
            "DIAGNOSTICS KEYS session=S3 keys=combat,aggroRange",
            "QUESTION DEF session=S3 q=p title=P keys=aggroRange rows= audit= marks=",
            "QUESTION CONTROL session=S3 q=p name=c key=aggroRange has=applies=true repeats=1",
            "QUESTION CHECK session=S3 q=p name=swing kind=followedBy key=aggroRange has=applies=true"
            " row=EVIDENCE%20 rowHas=HandSwing%20session= within=2 combat=false severity=contradiction",
            "DIAG session=S3 sample=1 elapsed=0 t=100.000 epoch=1 BASELINE pull=0",
            "  combat=plain:false", "  aggroRange=plain:applies=true reason=x within5=false",
            "EVIDENCE mainHandSwing session=S3 t=101.200 epoch=1 timing-only",
            "DIAG session=S3 sample=2 elapsed=1 t=101.500 epoch=1 SAMPLE pull=1",
            "  combat=plain:true", "  aggroRange=plain:applies=false reason=player in combat within5=nil",
            "DIAG session=S3 sample=3 elapsed=20 t=120.000 epoch=2 SAMPLE pull=1",
            "  combat=plain:false", "  aggroRange=plain:applies=true reason=x within5=false",
            "EVIDENCE rangedSwing session=S3 t=120.500 epoch=2 timing-only",
            "EVIDENCE mainHandSwing session=S3 t=125.000 epoch=2 timing-only",
            "DIAGNOSTICS STOP session=S3 samples=3 changes=3 pulls=1 failures=0 t=130.000 marks=0"]
    check = ap.analyze_session(ap.split_sessions(rows)[0])["questions"][0]["checks"][0]
    assert check["entries"] == 2
    assert check["contradictions"] == 1, "only a melee swing inside the window contradicts"
    assert check["examples"][0]["t"] == 100.0


def test_tally_honors_has_and_lacks():
    rows = ["DIAGNOSTICS START session=S6 t=0.000 question=gcd mode=question limit=1200",
            "DIAGNOSTICS KEYS session=S6 keys=combat",
            "QUESTION DEF session=S6 q=g title=G keys= rows=gcd audit= marks=",
            "QUESTION CONTROL session=S6 q=g name=c row=EVIDENCE%20gcd%20 repeats=1",
            "QUESTION CHECK session=S6 q=g name=combat kind=tally row=EVIDENCE%20gcd%20 has=combat=true field=gcd",
            "QUESTION CHECK session=S6 q=g name=all kind=tally row=EVIDENCE%20gcd%20 field=gcd",
            "QUESTION CHECK session=S6 q=g name=hasted kind=stats row=EVIDENCE%20gcd%20"
            " lacks=haste=0.00 field=gcd",
            "DIAG session=S6 sample=1 elapsed=0 t=100.000 epoch=0 BASELINE pull=0", "  combat=plain:false",
            "EVIDENCE gcd session=S6 t=101.000 epoch=0 spell=1243 base=1243 from=success cast=0 gcd=1.500"
            " haste=0.00 combat=false",
            "EVIDENCE gcd session=S6 t=103.000 epoch=0 spell=1243 base=1243 from=success cast=0 gcd=1.304"
            " haste=15.00 combat=false",
            "EVIDENCE gcd session=S6 t=105.000 epoch=0 spell=591 base=585 from=start cast=1739 gcd=secret"
            " haste=secret combat=true",
            "DIAGNOSTICS STOP session=S6 samples=1 changes=1 pulls=0 failures=0 t=130.000 marks=0"]
    checks = {c["name"]: c for c in ap.analyze_session(ap.split_sessions(rows)[0])["questions"][0]["checks"]}
    assert checks["combat"]["counts"] == {"secret": 1}, "has filters a tally"
    assert checks["all"]["counts"] == {"1.500": 1, "1.304": 1, "secret": 1}
    assert (checks["hasted"]["n"], checks["hasted"]["min"]) == (1, 1.304), "haste=0.00 is a whole-field match"


def test_stats_summarize_numeric_fields():
    rows = ["DIAGNOSTICS START session=S5 t=0.000 question=swing mode=question limit=1200",
            "DIAGNOSTICS KEYS session=S5 keys=combat",
            "QUESTION DEF session=S5 q=s title=S keys= rows=mainHandSwing,rage audit= marks=",
            "QUESTION CONTROL session=S5 q=s name=c row=EVIDENCE%20mainHandSwing%20 has=afterCast=none repeats=1",
            "QUESTION CHECK session=S5 q=s name=slam kind=stats row=EVIDENCE%20mainHandSwing%20"
            " has=afterCast=1240193 field=ratio",
            "QUESTION CHECK session=S5 q=s name=reckless kind=stats row=EVIDENCE%20rage%20"
            " has=cause=swing,;1329555: lacks=;78:0. field=delta",
            "QUESTION CHECK session=S5 q=s name=none kind=stats row=EVIDENCE%20mainHandSwing%20"
            " has=afterCast=78 field=ratio",
            "DIAG session=S5 sample=1 elapsed=0 t=100.000 epoch=0 BASELINE pull=1", "  combat=plain:true",
            "EVIDENCE mainHandSwing session=S5 t=101.000 epoch=0 gap=2.000 ratio=1.00 afterCast=none",
            "EVIDENCE mainHandSwing session=S5 t=104.000 epoch=0 gap=3.000 ratio=1.50 afterCast=1240193 sinceCast=2.0",
            "EVIDENCE mainHandSwing session=S5 t=107.400 epoch=0 gap=3.400 ratio=1.70 afterCast=1240193 sinceCast=2.0",
            "EVIDENCE mainHandSwing session=S5 t=110.000 epoch=0 gap=unknown ratio=unknown afterCast=1240193",
            "EVIDENCE mainHandSwing session=S5 t=112.000 epoch=0 gap=2.000 ratio=1.00 afterCast=12401930",
            "EVIDENCE rage session=S5 t=112.100 epoch=0 rage=30 delta=9 sinceSwing=0.1 cause=swing recent=;1329555:1.0;",
            "EVIDENCE rage session=S5 t=114.100 epoch=0 rage=25 delta=-5 sinceSwing=0.1 cause=swing"
            " recent=;78:0.1;1329555:3.0;",
            "EVIDENCE rage session=S5 t=116.100 epoch=0 rage=36 delta=11 sinceSwing=0.1 cause=swing"
            " recent=;1329555:5.0;",
            "DIAGNOSTICS STOP session=S5 samples=1 changes=1 pulls=1 failures=0 t=130.000 marks=0"]
    checks = {c["name"]: c for c in ap.analyze_session(ap.split_sessions(rows)[0])["questions"][0]["checks"]}
    assert checks["slam"] == {"name": "slam", "kind": "stats", "n": 2, "min": 1.5, "median": 1.6, "max": 1.7}, \
        "a whole-field id match; unknown cells are skipped"
    assert (checks["reckless"]["n"], checks["reckless"]["median"]) == (2, 10.0), "lacks excludes the next-swing row"
    assert checks["none"] == {"name": "none", "kind": "stats", "n": 0}
    assert ap._format_check(checks["slam"]) == "slam: n=2 min=1.5 median=1.6 max=1.7"
    assert ap._format_check(checks["none"]) == "none: no values"


def test_fight_wide_marks():
    rows = ["DIAGNOSTICS START session=S4 t=0.000 question=all mode=general limit=1200",
            "DIAGNOSTICS KEYS session=S4 keys=combat,count",
            "QUESTION DEF session=S4 q=m title=M keys=count rows= audit= marks=add",
            "QUESTION CONTROL session=S4 q=m name=c mark=add repeats=1",
            "QUESTION CHECK session=S4 q=m name=fight kind=afterMark mark=add key=count lacks=n=0 scope=combat",
            "QUESTION CHECK session=S4 q=m name=window kind=afterMark mark=add key=count lacks=n=0 within=2",
            "DIAG session=S4 sample=1 elapsed=0 t=100.000 epoch=0 BASELINE pull=0",
            "  combat=plain:false", "  count=plain:n=0",
            "MARK session=S4 t=101.000 epoch=0 combat=false label=add",      # typed before the pull
            "DIAG session=S4 sample=2 elapsed=8 t=108.000 epoch=1 SAMPLE pull=1", "  combat=plain:true",
            "DIAG session=S4 sample=3 elapsed=12 t=112.000 epoch=1 SAMPLE pull=1", "  count=plain:n=1",
            "DIAG session=S4 sample=4 elapsed=20 t=120.000 epoch=1 SAMPLE pull=1",
            "  combat=plain:false", "  count=plain:n=0",
            "MARK session=S4 t=125.000 epoch=1 combat=false label=add",      # no fight follows
            "MARK session=S4 t=160.000 epoch=1 combat=false label=add",      # far before the next pull
            "DIAG session=S4 sample=5 elapsed=80 t=180.000 epoch=2 SAMPLE pull=2", "  combat=plain:true",
            "  count=plain:n=1",
            "DIAGNOSTICS STOP session=S4 samples=5 changes=5 pulls=2 failures=0 t=190.000 marks=3"]
    checks = {c["name"]: c for c in ap.analyze_session(ap.split_sessions(rows)[0])["questions"][0]["checks"]}
    assert checks["fight"]["hits"] == 1 and checks["fight"]["misses"] == 2, checks["fight"]
    assert checks["window"]["hits"] == 0, "a fixed window misses a mark typed before the pull"


def test_after_trigger_row():
    """Recorded rows stand in for a mark: any listed field picks the trigger rows."""
    rows = ["DIAGNOSTICS START session=S8 t=0.000 question=all mode=general limit=1200",
            "DIAGNOSTICS KEYS session=S8 keys=combat,count",
            "QUESTION DEF session=S8 q=m title=M keys=count rows=cast audit= marks=",
            "QUESTION CONTROL session=S8 q=m name=c key=count lacks=n=0",
            "QUESTION CHECK session=S8 q=m name=cc kind=afterMark key=count lacks=n=0 within=2"
            " triggerRow=EVIDENCE%20cast%20 triggerAny=base=118,base=5782",
            "DIAG session=S8 sample=1 elapsed=0 t=100.000 epoch=0 BASELINE pull=0",
            "  combat=plain:true", "  count=plain:n=0",
            "EVIDENCE cast session=S8 t=101.000 epoch=0 UNIT_SPELLCAST_SUCCEEDED spell=plain:12824 base=118",
            "DIAG session=S8 sample=2 elapsed=2 t=102.000 epoch=0 SAMPLE pull=1", "  count=plain:n=1",
            "DIAG session=S8 sample=3 elapsed=3 t=103.000 epoch=0 SAMPLE pull=1", "  count=plain:n=0",
            "EVIDENCE cast session=S8 t=104.000 epoch=0 UNIT_SPELLCAST_SUCCEEDED spell=plain:1180 base=1180",
            "EVIDENCE cast session=S8 t=110.000 epoch=0 UNIT_SPELLCAST_SUCCEEDED spell=plain:5782 base=5782",
            "EVIDENCE cast session=S8 t=120.000 epoch=0 UNIT_SPELLCAST_SUCCEEDED spell=plain:1181 base=1181",
            "DIAGNOSTICS STOP session=S8 samples=3 changes=3 pulls=1 failures=0 t=130.000 marks=0"]
    check = ap.analyze_session(ap.split_sessions(rows)[0])["questions"][0]["checks"][0]
    assert (check["hits"], check["already"], check["misses"]) == (1, 0, 1), check


def test_ratio_counts_rows_per_rows():
    rows = ["DIAGNOSTICS START session=S7 t=0.000 question=stability mode=question limit=1200",
            "DIAGNOSTICS KEYS session=S7 keys=combat",
            "QUESTION DEF session=S7 q=s title=S keys= rows=flip audit= marks=",
            "QUESTION CONTROL session=S7 q=s name=c row=EVIDENCE%20flip%20 has=event=press repeats=1",
            "QUESTION CHECK session=S7 q=s name=perPress kind=ratio row=EVIDENCE%20flip%20"
            " has=event=flip,combat=true per=event=press,combat=true",
            "QUESTION CHECK session=S7 q=s name=nothing kind=ratio row=EVIDENCE%20flip%20"
            " has=event=flip per=event=never",
            "QUESTION CHECK session=S7 q=s name=spellPerPress kind=ratio row=EVIDENCE%20flip%20"
            " has=event=flip,combat=true lacks=to=wait per=event=press,combat=true",
            "DIAG session=S7 sample=1 elapsed=0 t=100.000 epoch=0 BASELINE pull=1", "  combat=plain:true",
            "EVIDENCE flip session=S7 t=101.000 epoch=0 event=press spell=100 lead=100 match=true combat=true",
            "EVIDENCE flip session=S7 t=101.100 epoch=0 event=flip from=100 to=200 gap=1.000 back=false combat=true",
            "EVIDENCE flip session=S7 t=101.200 epoch=0 event=flip from=200 to=100 gap=0.100 back=true combat=true",
            "EVIDENCE flip session=S7 t=102.000 epoch=0 event=press spell=100 lead=100 match=true combat=true",
            "EVIDENCE flip session=S7 t=102.500 epoch=0 event=flip from=100 to=300 gap=1.300 back=false combat=true",
            "EVIDENCE flip session=S7 t=102.600 epoch=0 event=flip from=300 to=wait:nil gap=0.100 back=false"
            " combat=true pair=300>wait:nil",
            "EVIDENCE flip session=S7 t=103.100 epoch=0 event=flip from=wait:nil to=400 gap=0.500 back=false"
            " combat=true pair=wait:nil>400",
            "EVIDENCE flip session=S7 t=130.000 epoch=0 event=flip from=300 to=none gap=27.500 back=false combat=false",
            "DIAGNOSTICS STOP session=S7 samples=1 changes=1 pulls=1 failures=0 t=140.000 marks=0"]
    checks = {c["name"]: c for c in ap.analyze_session(ap.split_sessions(rows)[0])["questions"][0]["checks"]}
    assert checks["perPress"] == {"name": "perPress", "kind": "ratio", "numerator": 5, "denominator": 2,
                                  "ratio": 2.5}, checks["perPress"]
    assert checks["spellPerPress"]["numerator"] == 4, "WAIT taking the slot is not a change of answer"
    assert checks["nothing"]["ratio"] is None, "no denominator rows: no ratio"
    assert ap._format_check(checks["perPress"]) == "perPress: 2.5 (5 per 2)"
    assert ap._format_check(checks["nothing"]) == "nothing: n/a (6 per 0)"


def context_capture(session_id, samples, keys="combat,instanceType,restrictions,probe,canary"):
    """samples: list of (t, [key lines]) or (t, [key lines], tag); the first is the BASELINE
    sample."""
    rows = [f"DIAGNOSTICS START session={session_id} t=0.000 question=all mode=general limit=1200",
            f"DIAGNOSTICS KEYS session={session_id} keys={keys}"]
    for index, (t, lines, *given) in enumerate(samples):
        tag = given[0] if given else ("BASELINE" if index == 0 else "SAMPLE")
        rows.append(f"DIAG session={session_id} sample={index + 1} elapsed={t} t={t}.000 epoch=1 {tag} pull=1")
        rows += ["  " + line for line in lines]
    end = samples[-1][0] + 10
    rows += [f"DIAGNOSTICS KEYS session={session_id} keys={keys}",
             f"DIAGNOSTICS STOP session={session_id} samples=9 changes=9 pulls=1 failures=0 t={end}.000 marks=0"]
    return rows


def world_fight(session_id, probe="plain:plain:x", canary="secrets.ShouldAurasBeSecret=plain:true cd.start=plain:"):
    return context_capture(session_id, [
        (0, ["canary=plain:secrets.ShouldAurasBeSecret=plain:false cd.start=plain:", "combat=plain:false",
             "instanceType=plain:none", "probe=plain:plain:x", "restrictions=plain:Combat=plain:false"]),
        # Edge sample: canary sorts before combat but belongs to the fight.
        (20, ["canary=plain:" + canary, "combat=plain:true", "restrictions=plain:Combat=plain:true"]),
        (40, ["probe=" + probe]),
        (60, ["probe=plain:plain:y"]),
        (80, ["combat=plain:false", "restrictions=plain:Combat=plain:false"]),
    ])


def fp_of(rows):
    return ap.analyze_session(ap.split_sessions(rows)[0])["fingerprint"]


def test_context_buckets_and_edge_booking():
    base = fp_of(world_fight("B"))
    assert base["recorded"] == ["canary", "combat", "instanceType", "probe", "restrictions"]
    assert "secrets.ShouldAurasBeSecret=true" in base["keys"]["canary"]["combat"]["values"], \
        "an edge sample's keys are booked to the context the sample ends in"
    assert base["contexts"]["combat"] >= 60
    raid = fp_of(context_capture("R", [
        (0, ["combat=plain:false", "instanceType=plain:raid", "probe=plain:plain:x",
             "restrictions=plain:Combat=plain:false Encounter=plain:false"]),
        (20, ["combat=plain:true", "probe=secret:<secret>",
              "restrictions=plain:Combat=plain:true Encounter=plain:true"]),
        (60, ["probe=secret:<secret>"]),
        (80, ["combat=plain:false", "restrictions=plain:Combat=plain:false Encounter=plain:false"]),
    ]))
    assert "combat raid+Encounter" in raid["keys"]["probe"]
    diff = ap.compare(base, raid)
    assert not [d for d in diff if d[0] == "CHANGED"], "an unbaselined context is never compared"
    assert any(level == "NEW CONTEXT" and "[combat raid+Encounter]" in text for level, text in diff), diff
    merged = ap.merge_baseline(base, raid)
    assert "combat" in merged["keys"]["probe"] and "combat raid+Encounter" in merged["keys"]["probe"], \
        "accepting a raid session keeps the open-world contexts it did not play"
    again = ap.compare(merged, raid)
    assert not any(level == "NEW CONTEXT" for level, _ in again)


def test_checkpoint_restates_without_counting():
    """A CHECKPOINT writes each key's last cell again without reading it. Out of combat it can
    repeat a cell from the fight, which must not be booked as an out-of-combat read."""
    fight = [
        (0, ["combat=plain:false", "instanceType=plain:none", "probe=plain:plain:x",
             "restrictions=plain:Combat=plain:false"]),
        (20, ["combat=plain:true", "probe=secret:<secret>", "restrictions=plain:Combat=plain:true"]),
        (80, ["combat=plain:false", "restrictions=plain:Combat=plain:false"]),
    ]
    plain = fp_of(context_capture("P", fight))
    restated = fp_of(context_capture("C", fight + [
        (90, ["combat=plain:false", "instanceType=plain:none", "probe=secret:<secret>",
              "restrictions=plain:Combat=plain:false"], "CHECKPOINT")]))
    assert restated["keys"] == plain["keys"], "a checkpoint adds no changes, classes or values"
    events = ap.build_timeline(ap.split_sessions(context_capture("C", fight + [
        (90, ["combat=plain:false"], "CHECKPOINT")]))[0])
    for spec in ({"kind": "implies", "key": "probe", "has": "nothing"},):
        ap._check_implies(spec, events, [])   # every check reads a checkpoint sample without error
    assert not [d for d in ap.compare(plain, restated) if d[0] == "CHANGED"], ap.compare(plain, restated)


def test_degraded_reads_values_and_new_fields():
    base = fp_of(world_fight("B"))
    nil = ap.compare(base, fp_of(world_fight("N", probe="nil:nil")))
    assert any(level == "CHANGED" and text.startswith("probe [combat]: now reads nil") for level, text in nil), nil
    flipped = ap.compare(base, fp_of(world_fight(
        "V", canary="secrets.ShouldAurasBeSecret=plain:false cd.start=plain:")))
    assert any(level == "CHANGED" and "secrets.ShouldAurasBeSecret: now false" in text
               for level, text in flipped), flipped
    churn = ap.compare(base, fp_of(world_fight(
        "C", canary="secrets.ShouldAurasBeSecret=plain:true cd.start=plain:")))
    assert not [d for d in churn if d[0] == "CHANGED"], churn
    newfield = ap.compare(base, fp_of(world_fight(
        "F", canary="secrets.ShouldAurasBeSecret=plain:true cd.start=plain: range.item5=nil: blockedFn=err:blocked")))
    assert any(level == "CHANGED" and "blockedFn: reads err (new field)" in text for level, text in newfield), newfield
    assert not any(status == "secret" for _, status in ap.field_statuses("plain:id=12 x=1"))
    assert ("id", "secret") in ap.field_statuses("plain:[1] id=<secret> mode=2")
    assert ("state", "secret") in ap.field_statuses("plain:state=secret lead=1")


def test_share_dominance():
    base = fp_of(context_capture("B", [
        (0, ["combat=plain:false", "probe=plain:plain:a"]),
        (20, ["combat=plain:true", "probe=secret:<secret>"])] +
        [(40 + 2 * i, [f"probe=plain:plain:{i}"]) for i in range(12)] +
        [(80, ["combat=plain:false"])], keys="combat,probe"))
    cur = fp_of(context_capture("S", [
        (0, ["combat=plain:false", "probe=plain:plain:a"]),
        (20, ["combat=plain:true", "probe=secret:<secret>"]),
        (40, ["probe=plain:plain:b"]),
        (60, ["probe=secret:<secret>"]),
        (61, ["probe=plain:plain:c"]),
        (62, ["probe=secret:<secret>"]),
        (63, ["probe=secret:<secret>"]),
        (64, ["probe=secret:<secret>"]),
        (80, ["combat=plain:false"])], keys="combat,probe"))
    diff = ap.compare(base, cur)
    assert any(level == "CHANGED" and "now mostly secret" in text for level, text in diff), diff


def test_merge_and_short_contexts():
    base = fp_of(world_fight("B"))
    # A session with plenty of open-world combat and three seconds in a dungeon fight.
    brief = fp_of(context_capture("P", [
        (0, ["combat=plain:false", "instanceType=plain:none", "probe=plain:plain:x",
             "restrictions=plain:Combat=plain:false"]),
        (10, ["combat=plain:true", "probe=plain:plain:y"]),
        (70, ["instanceType=plain:party", "probe=nil:nil"]),
        (73, ["combat=plain:false", "instanceType=plain:none"]),
    ]))
    assert "combat party" in brief["keys"]["probe"] and "combat party" not in ap.played_contexts(brief)
    diff = ap.compare(ap.merge_baseline(base, fp_of(world_fight("W"))), brief)
    assert not any("[combat party]" in text for _, text in diff), "a few seconds in a context are not compared"
    dungeon = {"version": 2, "keys": {"probe": {"combat party": {"changes": 95, "classes": {"plain": 95},
                                                                 "fields": {}, "values": {}}},
                                      "build": {"ooc": {"changes": 1, "classes": {"plain": 1},
                                                        "fields": {}, "values": {}}}},
               "contexts": {"combat party": 300.0, "ooc": 50.0}}
    merged = ap.merge_baseline(dungeon, brief)
    assert merged["keys"]["probe"]["combat party"]["changes"] == 95, "an unplayed context keeps the old baseline"
    assert merged["contexts"]["combat party"] == 300.0
    assert merged["keys"]["build"]["ooc"]["changes"] == 1, "a key that wrote no row keeps its baseline bucket"
    assert "combat" in merged["keys"]["probe"], "played contexts come from the session"


def test_version_one_baseline_loads():
    import json
    work = tempfile.mkdtemp()
    old = fp_of(general_capture("V1", ["plain:plain:x raw=plain:true", "plain:plain:y raw=plain:false"]))
    for key in old["keys"].values():
        for bucket in key.values():
            bucket.pop("values", None)
    for name in ("recorded", "contexts"):
        old.pop(name)
    old["version"] = 1
    with open(ap.baseline_path(work, "custom"), "w", encoding="utf-8") as handle:
        json.dump(old, handle)
    loaded = ap.load_baseline(work, "custom")
    assert loaded is not None, "version 1 baselines still load"
    cur = fp_of(general_capture("V2", ["secret:<secret>", "plain:plain:y raw=plain:false"]))
    diff = ap.compare(loaded, cur)
    assert any(level == "CHANGED" and text.startswith("probe [combat]: now reads secret") for level, text in diff), diff
    merged = ap.merge_baseline(loaded, cur)
    assert merged["version"] == 2 and "combat" in merged["keys"]["probe"]


def main():
    for test in (test_registry_is_valid, test_clean_capture_meets_controls,
                 test_contradictions_and_reset_marks, test_implies_allows_for_late_reads,
                 test_combat_exit_releases_latches,
                 test_legacy_capture_uses_registry, test_release_explained_by_target_cast,
                 test_fingerprint_classes, test_compare_detects_behavior_changes,
                 test_baseline_accept_and_compare_end_to_end, test_followed_by_independent_evidence,
                 test_fight_wide_marks, test_after_trigger_row, test_stats_summarize_numeric_fields,
                 test_tally_honors_has_and_lacks, test_ratio_counts_rows_per_rows,
                 test_context_buckets_and_edge_booking, test_checkpoint_restates_without_counting,
                 test_degraded_reads_values_and_new_fields,
                 test_share_dominance, test_merge_and_short_contexts, test_version_one_baseline_loads):
        test()
    print("analyze probe: registry validity, capture parsing, controls, checks, verdicts, legacy captures,"
          " evidence explanations, fingerprints, baseline comparison, accept flow, independent follow-up evidence, row-triggered checks, context buckets, degraded reads, tracked values, share dominance, per-context merge and version 1 baselines passed")


if __name__ == "__main__":
    main()
