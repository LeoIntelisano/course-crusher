"""Breakdown handlers: the kept draft, courses, the AI call, the live fit preview, and saving."""

impl BreakdownPage.restoreDraft -> None {
    kept: BreakdownDraft | None = ctx.breakdownDraft;
    if kept {
        course_id = kept.course_id;
        title = kept.title;
        due_at = kept.due_at;
        catch_up_at = kept.catch_up_at;
        description = kept.description;
        source = kept.source;
        rows = kept.rows;
    }
    restored = True;
}

impl BreakdownPage.discardDraft -> None {
    # A newer request number makes any fit preview still in flight drop its answer.
    fit_request = fit_request + 1;
    title = "";
    due_at = "";
    catch_up_at = "";
    description = "";
    source = "";
    rows = [];
    preview = None;
    editing = False;
    failure = "";
    notice = "";
}

impl BreakdownPage.loadCourses -> None {
    latest: list[CourseView] = [];
    try {
        latest = await list_courses();
    } except Exception as err {
        failure = error_message(err);
        return;
    }
    courses = latest;
    course_id = course_to_select([c.id for c in latest], course_id);
}

impl BreakdownPage.createCourse -> None {
    result: CourseResult | None = None;
    try {
        result = await add_course(new_code, "");
    } except Exception as err {
        failure = error_message(err);
        return;
    }
    if result and result.ok {
        courses = result.courses;
        matches = [c for c in result.courses if c.code == new_code.strip().upper()];
        course_id = matches[0].id if matches else (result.courses[0].id if result.courses else "");
        new_code = "";
        adding_course = False;
        failure = "";
        await ctx.refreshToday();
    } else {
        failure = result.error if result else "";
    }
}

impl BreakdownPage.breakDown -> None {
    if breaking {
        return;
    }
    if not description.strip() {
        failure = "Paste the assignment description first.";
        return;
    }
    breaking = True;
    notice = "";
    result: BreakdownResult | None = None;
    try {
        result = await break_down_assignment(description);
    } except Exception as err {
        failure = error_message(err);
        breaking = False;
        return;
    }
    breaking = False;
    if not result or not result.ok {
        failure = result.error if result else "The breakdown didn't come back.";
        return;
    }
    failure = "";
    editing = False;
    from_ai = True;
    reviewing = False;
    source = description.strip();
    next_rows = [
        DraftRow(title=step.title, tier=str(step.tier), minutes=step.estimated_duration)
        for step in result.subtasks
    ];
    rows = next_rows;
    await refreshFit(next_rows);
}

impl BreakdownPage.refreshFit(next_rows: list[DraftRow]) -> None {
    # Toggles fire refreshes without waiting; only the newest answer may land.
    fit_request = fit_request + 1;
    request = fit_request;
    chosen_rows = included_rows(next_rows);
    incomplete = invalid_schedule_row(next_rows);
    if incomplete > 0 {
        preview = None;
        failure = f"Subtask {incomplete}: choose both a date and start time, or clear both.";
        return;
    }
    if not chosen_rows {
        preview = None;
        return;
    }
    drafts = [
        SubtaskDraft(title=row.title, tier=row.tier, estimated_duration=row.minutes)
        for row in chosen_rows
    ];
    result: FitResult | None = None;
    try {
        result = await preview_fit(default_title(title, source), due_at, drafts, manual_starts(next_rows), catch_up_at);
    } except Exception as err {
        if request == fit_request {
            preview = None;
            failure = error_message(err);
        }
        return;
    }
    if request != fit_request {
        return;
    }
    if result and result.ok {
        preview = result.preview;
        failure = "";
    } else {
        preview = None;
        failure = result.error if result else "";
    }
}

impl BreakdownPage.addToPlan -> None {
    if not course_id {
        failure = "Add or select a course before adding this assignment to your plan.";
        return;
    }
    chosen_rows = included_rows(rows);
    if not chosen_rows {
        failure = "Select at least one subtask to add.";
        return;
    }
    if preview is None {
        failure = "Review a valid schedule before approving it.";
        return;
    }
    saving = True;
    drafts = [
        SubtaskDraft(title=row.title, tier=row.tier, estimated_duration=row.minutes)
        for row in chosen_rows
    ];
    result: CourseResult | None = None;
    try {
        result = await add_assignment(
            course_id, default_title(title, source), source, due_at, drafts, approved_starts(preview), catch_up_at
        );
    } except Exception as err {
        failure = error_message(err);
        saving = False;
        return;
    }
    saving = False;
    if not result or not result.ok {
        failure = result.error if result else "Couldn't add the subtasks.";
        return;
    }
    noun = "subtask" if len(chosen_rows) == 1 else "subtasks";
    notice = f"Approved. {len(chosen_rows)} {noun} added to your plan at the times you reviewed.";
    reviewing = False;
    failure = "";
    rows = [];
    preview = None;
    editing = False;
    title = "";
    due_at = "";
    catch_up_at = "";
    description = "";
    source = "";
    courses = result.courses;
    await ctx.refreshToday();
}
