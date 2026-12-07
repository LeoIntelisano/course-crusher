"""Sample Canvas drafts in the student's timezone."""
import from datetime { datetime, timedelta, timezone }
import from account.schema { ensure_profile }
import from connectors.canvas_assignments { CanvasAssignmentDraft, load_assignment_fixture }
import from shared.timefmt { parse_zone }

def sample_assignments(zone: str, now: datetime | None = None) -> list[CanvasAssignmentDraft] {
    drafts = load_assignment_fixture("fixtures/canvas/assignments.json");
    local = (now or datetime.now(timezone.utc)).astimezone(parse_zone(zone));
    sample_due = (local + timedelta(days=7)).replace(hour=23, minute=59, second=0, microsecond=0);
    for draft in drafts {
        if draft.due_at {
            draft.due_at = sample_due.strftime("%Y-%m-%dT%H:%M");
        }
    }
    return drafts;
}

def:protect list_canvas_samples() -> list[CanvasAssignmentDraft] {
    return sample_assignments(ensure_profile().timezone);
}
