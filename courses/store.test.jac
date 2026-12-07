import from datetime { datetime, timedelta, timezone }
import from jaclang.testing.testing { JacTestClient }
import from shared.api_testing { call, sign_up, signed_in_client }

def subtask_draft(title: str, tier: str = "Deep Work", minutes: int = 30) -> dict[str, any] {
    return {"title": title, "tier": tier, "estimated_duration": minutes};
}

def create_course(client: JacTestClient, code: str, name: str = "") -> dict[str, any] {
    result = call(client, "add_course", {"code": code, "name": name});
    assert result["ok"], result["error"];
    return [c for c in result["courses"] if c["code"] == code.upper()][0];
}

def create_assignment(client: JacTestClient, course_id: str, subtasks: list[dict[str, any]], due_at: str | None = None) -> dict[str, any] {
    return call(client, "add_assignment", {
        "course_id": course_id,
        "title": "Project 2",
        "description": "Implement logistic regression from scratch.",
        "due_at": due_at if due_at is not None else (datetime.now(timezone.utc) + timedelta(days=7)).isoformat(),
        "subtasks": subtasks
    });
}

test "courses are added, upper-cased, sorted and de-duplicated" {
    client = signed_in_client();
    try {
        create_course(client, "phys 240", "Physics");
        create_course(client, "EECS 445", "Machine Learning");
        duplicate = call(client, "add_course", {"code": "eecs 445", "name": ""});
        empty = call(client, "add_course", {"code": "   ", "name": ""});
        too_long = call(client, "add_course", {"code": "X" * 21, "name": ""});

        listed = call(client, "list_courses");
        assert [(c["code"], c["name"]) for c in listed] == [("EECS 445", "Machine Learning"), ("PHYS 240", "Physics")];
        assert not duplicate["ok"] and "already have EECS 445" in duplicate["error"];
        assert not empty["ok"] and "Course code is required" in empty["error"];
        assert not too_long["ok"] and "under 20 characters" in too_long["error"];
    } finally {
        client.close();
    }
}

test "class meetings are validated and summarized" {
    client = signed_in_client();
    try {
        course = create_course(client, "EECS 445");
        added = call(client, "add_meeting", {
            "course_id": course["id"], "kind": "Lecture", "weekdays": [2, 0, 0],
            "start": "11:00", "end": "12:20", "location": "Chrysler 220"
        });
        no_days = call(client, "add_meeting", {
            "course_id": course["id"], "kind": "Lab", "weekdays": [], "start": "14:00", "end": "16:00", "location": ""
        });
        bad_day = call(client, "add_meeting", {
            "course_id": course["id"], "kind": "Lab", "weekdays": [7], "start": "14:00", "end": "16:00", "location": ""
        });
        backwards = call(client, "add_meeting", {
            "course_id": course["id"], "kind": "Lab", "weekdays": [1], "start": "16:00", "end": "14:00", "location": ""
        });

        meeting = added["courses"][0]["meetings"][0];
        assert meeting["weekdays"] == [0, 2];
        assert meeting["summary"] == "Mon Wed 11:00 AM – 12:20 PM · Chrysler 220";
        assert not no_days["ok"] and "at least one weekday" in no_days["error"];
        assert not bad_day["ok"];
        assert not backwards["ok"] and "end after it starts" in backwards["error"];
        removed = call(client, "remove_meeting", {"meeting_id": meeting["id"]});
        assert removed["courses"][0]["meetings"] == [];
    } finally {
        client.close();
    }
}

test "courses, class times and open subtasks are capped per student" {
    client = signed_in_client();
    try {
        for n in range(20) {
            assert call(client, "add_course", {"code": f"C{n}", "name": ""})["ok"];
        }
        too_many_courses = call(client, "add_course", {"code": "C20", "name": ""});
        course_id = call(client, "list_courses")[0]["id"];
        for n in range(10) {
            assert call(client, "add_meeting", {
                "course_id": course_id, "kind": "Lecture", "weekdays": [n % 7],
                "start": "09:00", "end": "10:00", "location": ""
            })["ok"];
        }
        too_many_meetings = call(client, "add_meeting", {
            "course_id": course_id, "kind": "Lab", "weekdays": [0], "start": "11:00", "end": "12:00", "location": ""
        });
        for n in range(16) {
            assert create_assignment(client, course_id, [subtask_draft(f"Step {k}") for k in range(25)])["ok"];
        }
        too_many_tasks = create_assignment(client, course_id, [subtask_draft("One more")]);

        assert not too_many_courses["ok"] and "up to 20 courses" in too_many_courses["error"];
        assert not too_many_meetings["ok"] and "up to 10 class times" in too_many_meetings["error"];
        assert not too_many_tasks["ok"] and "capped at 400 open subtasks" in too_many_tasks["error"];
    } finally {
        client.close();
    }
}

test "a class time with a UTC offset is rejected, not a server error" {
    client = signed_in_client();
    try {
        course = create_course(client, "EECS 445");
        result = call(client, "add_meeting", {
            "course_id": course["id"], "kind": "Lab", "weekdays": [1], "start": "14:00+02:00", "end": "16:00", "location": ""
        });

        assert not result["ok"] and "Use 24-hour HH:MM" in result["error"];
    } finally {
        client.close();
    }
}

test "an assignment saves its confirmed subtasks in order" {
    client = signed_in_client();
    try {
        course = create_course(client, "EECS 445");
        result = create_assignment(client, course["id"], [
            subtask_draft("Set up train.py", "Deep Work", 35),
            subtask_draft("Run the ablation", "Shallow Work", 25),
            subtask_draft("Submit to Canvas", "Low Energy", 10)
        ]);

        assert result["ok"], result["error"];
        saved = result["courses"][0];
        assignment = saved["assignments"][0];
        assert datetime.fromisoformat(assignment["due_at"]) > datetime.now(timezone.utc);
        assert [(t["order"], t["title"], t["tier"]) for t in assignment["tasks"]] == [
            (1, "Set up train.py", "Deep Work"), (2, "Run the ablation", "Shallow Work"), (3, "Submit to Canvas", "Low Energy")
        ];
        assert (assignment["open_minutes"], saved["open_tasks"], saved["open_minutes"]) == (70, 3, 70);
    } finally {
        client.close();
    }
}

test "add_assignment rejects bad subtasks and saves nothing" {
    client = signed_in_client();
    try {
        course = create_course(client, "EECS 445");
        cases = [
            ([], "Select at least one subtask"),
            ([subtask_draft("  ")], "Subtask 1 title is required"),
            ([subtask_draft("Ok"), subtask_draft("Bad", "Medium Work")], "Subtask 2 has an unknown tier"),
            ([subtask_draft("Zero", minutes=0)], "needs 1 to 480 minutes"),
            ([subtask_draft("Huge", minutes=481)], "needs 1 to 480 minutes"),
            ([subtask_draft(f"Step {n}") for n in range(26)], "at most 25 subtasks")
        ];
        for (subtasks, message) in cases {
            result = create_assignment(client, course["id"], subtasks);
            assert not result["ok"] and message in result["error"], f"{message}: {result['error']}";
        }
        bad_due = create_assignment(client, course["id"], [subtask_draft("Ok")], due_at="whenever");
        far_due = create_assignment(client, course["id"], [subtask_draft("Ok")], due_at="9999-12-31T23:59+00:00");
        assert not bad_due["ok"] and "Due date" in bad_due["error"];
        assert not far_due["ok"] and "within the next five years" in far_due["error"];
        no_course = call(client, "add_assignment", {
            "course_id": "missing", "title": "T", "description": "", "due_at": "", "subtasks": [subtask_draft("Ok")]
        });
        assert not no_course["ok"];
        assert call(client, "list_courses")[0]["assignments"] == [];
    } finally {
        client.close();
    }
}

test "completing a subtask updates the course totals" {
    client = signed_in_client();
    try {
        course = create_course(client, "EECS 445");
        saved = create_assignment(client, course["id"], [subtask_draft("One", minutes=20), subtask_draft("Two", minutes=40)]);
        first = saved["courses"][0]["assignments"][0]["tasks"][0];

        done = call(client, "set_task_done", {"task_id": first["id"], "done": True});
        undone = call(client, "set_task_done", {"task_id": first["id"], "done": False});

        assert done["courses"][0]["assignments"][0]["tasks"][0]["done"];
        assert done["courses"][0]["open_minutes"] == 40;
        assert done["courses"][0]["assignments"][0]["done_count"] == 1;
        assert undone["courses"][0]["open_minutes"] == 60;
    } finally {
        client.close();
    }
}

test "removing a course removes its assignments and subtasks" {
    client = signed_in_client();
    try {
        course = create_course(client, "EECS 445");
        create_assignment(client, course["id"], [subtask_draft("One")]);
        task_id = call(client, "list_courses")[0]["assignments"][0]["tasks"][0]["id"];

        removed = call(client, "remove_course", {"course_id": course["id"]});
        orphan = call(client, "set_task_done", {"task_id": task_id, "done": True});

        assert removed["ok"] and removed["courses"] == [];
        assert not orphan["ok"];
        assert call(client, "get_today")["open_tasks"] == 0;
    } finally {
        client.close();
    }
}

test "removing an assignment keeps the course" {
    client = signed_in_client();
    try {
        course = create_course(client, "EECS 445");
        saved = create_assignment(client, course["id"], [subtask_draft("One")]);

        removed = call(client, "remove_assignment", {"assignment_id": saved["courses"][0]["assignments"][0]["id"]});

        assert removed["ok"] and removed["courses"][0]["assignments"] == [];
        assert not call(client, "remove_assignment", {"assignment_id": "gone"})["ok"];
    } finally {
        client.close();
    }
}

test "students cannot see or change each other's courses" {
    client = signed_in_client("owner@example.com");
    try {
        course = create_course(client, "EECS 445");
        create_assignment(client, course["id"], [subtask_draft("Private step")]);
        task_id = call(client, "list_courses")[0]["assignments"][0]["tasks"][0]["id"];

        sign_up(client, "intruder@example.com");
        listed = call(client, "list_courses");
        delete_attempt = call(client, "remove_course", {"course_id": course["id"]});
        complete_attempt = call(client, "set_task_done", {"task_id": task_id, "done": True});

        assert listed == [];
        assert not delete_attempt["ok"] and not complete_attempt["ok"];
    } finally {
        client.close();
    }
}

test "course tags are cleaned, de-duplicated and capped" {
    client = signed_in_client();
    try {
        course = create_course(client, "EECS 445", "Machine Learning");
        saved = call(client, "set_course_tags", {"course_id": course["id"], "tags": ["  ML ", "ML", "", "Wiens lecture"]});
        too_many = call(client, "set_course_tags", {"course_id": course["id"], "tags": [f"t{n}" for n in range(11)]});
        too_long = call(client, "set_course_tags", {"course_id": course["id"], "tags": ["x" * 41]});
        missing = call(client, "set_course_tags", {"course_id": "gone", "tags": ["ML"]});

        assert saved["ok"] and saved["courses"][0]["tags"] == ["ML", "Wiens lecture"];
        assert not too_many["ok"] and "up to 10" in too_many["error"];
        assert not too_long["ok"] and "under 40 characters" in too_long["error"];
        assert not missing["ok"];
        assert call(client, "list_courses")[0]["tags"] == ["ML", "Wiens lecture"];
    } finally {
        client.close();
    }
}

test "new courses get the next palette color and colors can be changed" {
    client = signed_in_client();
    try {
        first = create_course(client, "EECS 445");
        second = create_course(client, "PHYS 240");
        changed = call(client, "set_course_color", {"course_id": first["id"], "color": "rose"});
        bad = call(client, "set_course_color", {"course_id": first["id"], "color": "#ff0000"});

        assert (first["color"], second["color"]) == ("indigo", "teal");
        assert changed["ok"] and [c["color"] for c in changed["courses"] if c["code"] == "EECS 445"] == ["rose"];
        assert not bad["ok"] and "Pick one of" in bad["error"];
        third = create_course(client, "COMM 261");
        assert third["color"] == "indigo";
    } finally {
        client.close();
    }
}

test "events can be linked to a course, to none, and unlinked" {
    client = signed_in_client();
    try {
        course = create_course(client, "EECS 445");
        linked = call(client, "link_event", {"event_title": "  Wiens  office hours ", "course_id": course["id"]});
        relinked = call(client, "link_event", {"event_title": "wiens office hours", "course_id": ""});
        relinked_again = call(client, "link_event", {"event_title": "Wiens office hours", "course_id": course["id"]});
        missing_course = call(client, "link_event", {"event_title": "Something", "course_id": "gone"});
        blank = call(client, "link_event", {"event_title": "   ", "course_id": course["id"]});
        unlinked = call(client, "unlink_event", {"event_title": "WIENS OFFICE HOURS"});
        unlinked_twice = call(client, "unlink_event", {"event_title": "Wiens office hours"});

        assert linked["ok"] and linked["courses"][0]["linked_events"] == ["Wiens office hours"];
        assert relinked["ok"] and relinked["courses"][0]["linked_events"] == [];
        assert relinked_again["courses"][0]["linked_events"] == ["Wiens office hours"];
        assert not missing_course["ok"] and not blank["ok"];
        assert unlinked["ok"] and unlinked["courses"][0]["linked_events"] == [];
        assert not unlinked_twice["ok"];
    } finally {
        client.close();
    }
}

test "removing a course drops the event links that pointed to it" {
    client = signed_in_client();
    try {
        course = create_course(client, "EECS 445");
        call(client, "link_event", {"event_title": "Study group", "course_id": course["id"]});

        call(client, "remove_course", {"course_id": course["id"]});
        again = create_course(client, "EECS 445");

        assert again["linked_events"] == [];
        assert not call(client, "unlink_event", {"event_title": "Study group"})["ok"];
    } finally {
        client.close();
    }
}

test "approved times are saved by position and junk is dropped" {
    client = signed_in_client();
    try {
        course = create_course(client, "EECS 445");
        result = call(client, "add_assignment", {
            "course_id": course["id"],
            "title": "Lab report",
            "description": "",
            "due_at": "",
            "subtasks": [subtask_draft("Outline"), subtask_draft("Draft"), subtask_draft("Submit")],
            "approved_starts": ["2026-10-20T15:00:00+00:00", "not a time"]
        });

        assert result["ok"], result["error"];
        tasks = result["courses"][0]["assignments"][0]["tasks"];
        assert [t["approved_start"] for t in tasks] == ["2026-10-20T15:00:00+00:00", "", ""];
    } finally {
        client.close();
    }
}

test "subtasks saved without approved times have none" {
    client = signed_in_client();
    try {
        course = create_course(client, "EECS 445");
        result = create_assignment(client, course["id"], [subtask_draft("Outline")]);

        assert result["courses"][0]["assignments"][0]["tasks"][0]["approved_start"] == "";
    } finally {
        client.close();
    }
}

test "clean_starts pads, trims and normalizes" {
    assert clean_starts([], 2) == ["", ""];
    assert clean_starts([" 2026-10-20T11:00:00-04:00 ", "2026-10-20T11:00:00"], 2) == ["2026-10-20T11:00:00-04:00", ""];
    assert clean_starts(["2026-10-20T11:00:00+00:00", "2026-10-21T11:00:00+00:00"], 1) == ["2026-10-20T11:00:00+00:00"];
}


test "overdue assignments need consent and retain the original deadline" {
    client = signed_in_client();
    try {
        call(client, "setup_account", {"display_name": "Deadline test", "timezone": "UTC"});
        course = create_course(client, "TEST 101");
        now = datetime.now(timezone.utc);
        old_due = (now - timedelta(days=1)).isoformat();
        target = (now + timedelta(days=3)).isoformat();
        payload = {"course_id": course["id"], "title": "Late report", "description": "Finish report", "due_at": old_due, "subtasks": [subtask_draft("Submit report", "Low Energy", 15)]};
        rejected = call(client, "add_assignment", payload);
        assert not rejected["ok"] and "past due" in rejected["error"];
        assert call(client, "list_courses")[0]["assignments"] == [];
        preview = call(client, "preview_fit", {"title": "Late report", "due_at": old_due, "subtasks": payload["subtasks"]});
        assert not preview["ok"] and "past due" in preview["error"];
        payload["catch_up_at"] = old_due;
        assert not call(client, "add_assignment", payload)["ok"];
        payload["catch_up_at"] = target;
        preview = call(client, "preview_fit", {"title": "Late report", "due_at": old_due, "catch_up_at": target, "subtasks": payload["subtasks"]});
        assert preview["ok"] and preview["preview"]["blocks"][0]["placed"];
        assert call(client, "add_assignment", payload)["ok"];
        saved = call(client, "list_courses")[0]["assignments"][0];
        assert saved["due_at"] == old_due and saved["catch_up_at"] == target;
        items = [item for day in call(client, "get_week")["days"] for item in day["items"]];
        assert len(items) == 1 and items[0]["catch_up"];
        assert datetime.fromisoformat(items[0]["end"]) <= datetime.fromisoformat(target);
    } finally { client.close(); }
}

test "saved durations persist and update the planner without changing other task fields" {
    client = signed_in_client("duration-owner@example.com");
    try {
        course = create_course(client, "TEST 101");
        result = create_assignment(client, course["id"], [subtask_draft("Editable step", "Shallow Work", 60)]);
        task = result["courses"][0]["assignments"][0]["tasks"][0];
        changed = call(client, "set_task_duration", {"task_id": task["id"], "minutes": 25});
        assert changed["ok"] and changed["courses"][0]["open_minutes"] == 25;
        saved = call(client, "list_courses")[0]["assignments"][0]["tasks"][0];
        assert saved["estimated_duration"] == 25;
        assert saved["title"] == task["title"] and saved["tier"] == task["tier"] and saved["done"] == task["done"];
        items = [item for day in call(client, "get_week")["days"] for item in day["items"] if item["task_id"] == task["id"]];
        assert len(items) == 1 and items[0]["minutes"] == 25;
        assert datetime.fromisoformat(items[0]["end"]) - datetime.fromisoformat(items[0]["start"]) == timedelta(minutes=25);
        for minutes in [0, -1, 481] {
            assert not call(client, "set_task_duration", {"task_id": task["id"], "minutes": minutes})["ok"];
        }
        assert call(client, "list_courses")[0]["assignments"][0]["tasks"][0]["estimated_duration"] == 25;
        assert not call(client, "set_task_duration", {"task_id": "missing", "minutes": 30})["ok"];
        sign_up(client, "duration-other@example.com");
        assert not call(client, "set_task_duration", {"task_id": task["id"], "minutes": 30})["ok"];
    } finally { client.close(); }
}
