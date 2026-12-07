import from datetime { datetime, timezone }

test "sample dates stay in the future in the profile timezone" {
    now = datetime(2030, 1, 1, 2, tzinfo=timezone.utc);
    drafts = sample_assignments("America/Detroit", now);
    assert drafts[0].due_at == "2030-01-07T23:59";
    assert "<" not in drafts[0].description;
    assert len(drafts) == 3;
    assert datetime.fromisoformat(drafts[0].due_at).date() > now.date();
}

test "missing sample fields stay empty" {
    drafts = sample_assignments("UTC", datetime(2030, 1, 1, 2, tzinfo=timezone.utc));
    assert drafts[0].due_at == "2030-01-08T23:59";
    assert drafts[2].needs_description;
    assert drafts[2].description == "";
    assert drafts[2].due_at == "";
}
