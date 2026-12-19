"""Hermetic tests: no logs, no ssh, no Claude, no Todoist."""

import json
import unittest
from unittest import mock

import triage


def finding(**changes):
    base = {"key": "reconnect-cancelled", "kind": "bug", "title": "Reconnect gives up",
            "problem": "It stops.", "evidence": ["33 times"], "suggestion": "Retry.",
            "confidence": "high", "existingTaskId": None}
    return dict(base, **changes)


def call(tool, given, result, error=False):
    return [
        {"type": "assistant", "message": {"content": [
            {"type": "tool_use", "id": "t1", "name": triage.TODOIST + tool, "input": given}]}},
        {"type": "user", "message": {"content": [
            {"type": "tool_result", "tool_use_id": "t1", "content": result, "is_error": error}]}}]


class Gathering(unittest.TestCase):
    def test_redact(self):
        text = triage.redact("/Users/someone/x me@example.com 10.0.0.5 127.0.0.1 token=abcdef123456")
        for secret in ("someone", "me@example.com", "10.0.0.5", "abcdef123456"):
            self.assertNotIn(secret, text)
        self.assertIn("127.0.0.1", text)

    def test_groups_ignore_ids_and_numbers(self):
        events = [{"eventMessage": "attempt %d for zone 16%02dabcdef failed" % (n, n),
                   "processImagePath": "/Applications/Centipede.app/Contents/MacOS/Centipede",
                   "subsystem": triage.SUBSYSTEM, "category": "app", "messageType": "Error",
                   "timestamp": "2026-12-1%d 10:00:00.1-0500" % n} for n in (3, 1, 2)]
        groups = triage.group_events(events)
        self.assertEqual(len(groups), 1)
        self.assertEqual((groups[0]["count"], groups[0]["first"][:10], groups[0]["last"][:10]),
                         (3, "2026-12-11", "2026-12-13"))

    def test_own_messages_come_before_louder_system_noise(self):
        noise = {"eventMessage": "nw", "subsystem": "com.apple.network", "timestamp": "2026-12-11"}
        own = {"eventMessage": "x", "subsystem": triage.SUBSYSTEM, "timestamp": "2026-12-11"}
        self.assertEqual(triage.group_events([noise] * 9 + [own])[0]["subsystem"], triage.SUBSYSTEM)

    def test_frames_of_the_faulting_thread(self):
        report = {"faultingThread": 1, "usedImages": [{"name": "Centipede"}],
                  "threads": [{"frames": []}, {"frames": [{"imageIndex": 0, "symbol": "boom()"}]}]}
        self.assertEqual(triage.frames(report), ["Centipede  boom()"])

    def test_unreachable_mac_is_a_gap(self):
        done = mock.Mock(returncode=255, stderr="ssh: timed out", stdout="")
        with mock.patch("subprocess.run", return_value=done):
            self.assertIn("timed out", triage.gather_from("other", 7)["gaps"][0])


class Claude(unittest.TestCase):
    def test_other_models_are_refused(self):
        triage.check_model({"modelUsage": {triage.MODEL: {}}})
        for used in ({}, {"claude-fable-5-2": {}}, {triage.MODEL: {}, "claude-fable-5-2": {}}):
            with self.assertRaises(triage.TriageError):
                triage.check_model({"modelUsage": used})

    def test_tasks_come_from_the_tool_result(self):
        page = json.dumps({"tasks": [{"id": "1", "content": "A"}], "hasMore": False})
        tasks = triage.parse_tasks(call("find-tasks", {"projectId": "P"}, page), "find-tasks", "P")
        self.assertEqual([t["id"] for t in tasks], ["1"])

    def test_no_partial_or_missing_task_list(self):
        partial = json.dumps({"tasks": [], "hasMore": True})
        for events in ([], call("find-tasks", {"projectId": "P"}, partial),
                       call("find-tasks", {"projectId": "other"}, '{"tasks": []}'),
                       call("find-tasks", {"projectId": "P"}, "denied", error=True)):
            with self.assertRaises(triage.TriageError):
                triage.parse_tasks(events, "find-tasks", "P")


class Choosing(unittest.TestCase):
    def test_new_finding_is_chosen_and_marked(self):
        chosen, skipped = triage.choose([finding()], [], [], 5)
        self.assertEqual((len(chosen), skipped), (1, []))
        task = triage.task_for(chosen[0])
        self.assertEqual(triage.filed_keys([task]), {"reconnect-cancelled"})
        self.assertEqual((task["content"], task["priority"]), ("Bug: Reconnect gives up", "p3"))

    def test_second_run_files_nothing(self):
        filed = dict(triage.task_for(finding()), id="1")
        self.assertEqual(triage.choose([finding()], [filed], [], 5)[0], [])
        self.assertEqual(triage.choose([finding(key="other-words")], [filed], [], 5)[0], [])

    def test_long_description_comes_back_as_a_preview(self):
        long = finding(problem="It stops. " * 200)
        task = triage.task_for(long)
        seen = {"id": "1", "content": "Renamed by hand",
                "descriptionPreview": task["description"][:150] + "…"}
        self.assertEqual(triage.filed_keys([seen]), {"reconnect-cancelled"})
        self.assertEqual(triage.choose([long], [seen], [], 5)[0], [])

    def test_judge_can_point_at_an_existing_task(self):
        task = {"id": "9", "content": "Same thing", "description": ""}
        for open_tasks, done_tasks in (([task], []), ([], [task])):
            chosen, skipped = triage.choose([finding(existingTaskId="9")], open_tasks, done_tasks, 5)
            self.assertEqual((chosen, len(skipped)), ([], 1))

    def test_made_up_task_id_does_not_hide_a_finding(self):
        self.assertEqual(len(triage.choose([finding(existingTaskId="nope")], [], [], 5)[0]), 1)

    def test_problem_that_came_back_is_filed_again(self):
        done = dict(triage.task_for(finding()), id="1")
        self.assertEqual(len(triage.choose([finding()], [], [done], 5)[0]), 1)

    def test_limit_keeps_crashes_and_low_confidence_is_dropped(self):
        found = [finding(key="idea", kind="idea", title="a"), finding(key="crash", kind="crash", title="b"),
                 finding(key="guess", confidence="low", title="c")]
        chosen, skipped = triage.choose(found, [], [], 1)
        self.assertEqual([f["key"] for f in chosen], ["crash"])
        self.assertEqual(len(skipped), 2)


class Filing(unittest.TestCase):
    def file(self, sent, after):
        with mock.patch.object(triage, "claude", return_value=call("add-tasks", {"tasks": sent}, "{}")), \
                mock.patch.object(triage, "read_tasks", return_value=(after, [], 0)):
            return triage.file_tasks([finding()], "P")

    def test_filing_is_checked_against_todoist(self):
        task = dict(triage.task_for(finding()), projectId="P")
        self.file([task], [task])
        for sent, after in (([dict(task, content="else")], [task]), ([task, task], [task]), ([task], [])):
            with self.assertRaises(triage.TriageError):
                self.file(sent, after)


if __name__ == "__main__":
    unittest.main()
