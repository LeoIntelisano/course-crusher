#!/usr/bin/env bash
# End-to-end check of the main flow in a real (headless) browser.
#
# Start the app with the canned breakdown so no API key is needed:
#   COURSE_CRUSHER_LLM_FIXTURE=e2e/breakdown_fixture.json jac run
# Then, in another terminal:
#   e2e/run.sh                     # defaults to http://localhost:8000
#   BASE_URL=http://localhost:8010 e2e/run.sh
#
# Each run signs up a fresh throwaway account, so it never touches real data.
set -euo pipefail

BASE_URL="${BASE_URL:-http://localhost:8000}"
JAC="${JAC:-jac}"
SESSION="cc-e2e-$$"
STAMP="$(date +%s)"
EMAIL="e2e-${STAMP}@coursecrusher.test"
PASSWORD="${E2E_PASSWORD:-e2e-local-${STAMP}}"
TIMEOUT_SECONDS=20

browse() { "$JAC" browse -s "$SESSION" "$@"; }
cleanup() { browse close >/dev/null 2>&1 || true; }
trap cleanup EXIT

step() { printf '• %s\n' "$1"; }
pass() { printf '  ✓ %s\n' "$1"; }
fail() { printf '  ✗ %s\n' "$1" >&2; exit 1; }

# Poll the page text until it contains $1.
expect_text() {
  local needle="$1" waited=0
  until browse get text body 2>/dev/null | grep -qF -- "$needle"; do
    sleep 1
    waited=$((waited + 1))
    [ "$waited" -lt "$TIMEOUT_SECONDS" ] || fail "page never showed: $needle"
  done
  pass "shows \"$needle\""
}

# Poll until the page text no longer contains $1.
expect_no_text() {
  local needle="$1" waited=0
  while browse get text body 2>/dev/null | grep -qF -- "$needle"; do
    sleep 1
    waited=$((waited + 1))
    [ "$waited" -lt "$TIMEOUT_SECONDS" ] || fail "page still shows: $needle"
  done
  pass "no longer shows \"$needle\""
}

expect_url() {
  local suffix="$1" waited=0
  until browse get url 2>/dev/null | grep -qE -- "${suffix}\$"; do
    sleep 1
    waited=$((waited + 1))
    [ "$waited" -lt "$TIMEOUT_SECONDS" ] || fail "never reached $suffix (at $(browse get url))"
  done
  pass "at $suffix"
}

# Click the first button whose text contains $1 (React handles synthetic clicks).
click_button() {
  local label="$1"
  browse eval "(() => { const b = [...document.querySelectorAll('button')].find(x => x.textContent.includes('$label') && !x.disabled); if (!b) throw new Error('no button: $label'); b.click(); return true; })()" >/dev/null \
    || fail "couldn't click \"$label\""
}

# Poll until the JavaScript expression $1 evaluates to $2 ($3 names it in the output).
expect_eval() {
  local expression="$1" expected="$2" label="$3" waited=0 actual=""
  until actual="$(browse eval "$expression" 2>/dev/null)"; [ "$actual" = "$expected" ]; do
    sleep 1
    waited=$((waited + 1))
    [ "$waited" -lt "$TIMEOUT_SECONDS" ] || fail "$label never became \"$expected\" (last: \"$actual\")"
  done
  pass "$label is \"$expected\""
}

expect_value() { expect_eval "document.querySelector('$1')?.value ?? ''" "$2" "$1"; }
expect_course() { expect_eval "document.querySelector('#bd-course')?.selectedOptions[0]?.textContent ?? ''" "$1" "selected course"; }

# Follow an in-app link. Unlike `browse navigate`, this keeps the app's state.
go_to() {
  local path="$1"
  browse eval "(() => { const a = document.querySelector('a[href=\"$path\"]'); if (!a) throw new Error('no link: $path'); a.click(); return true; })()" >/dev/null \
    || fail "couldn't follow the link to $path"
}

# Replace the value of an input or textarea React controls. Date/time inputs ignore
# synthetic typing, and `browse fill` types into a field without clearing it first.
set_value() {
  local selector="$1" value="$2"
  browse eval "(() => { const i = document.querySelector('$selector'); const proto = i instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype; Object.getOwnPropertyDescriptor(proto, 'value').set.call(i, '$value'); i.dispatchEvent(new Event('input', { bubbles: true })); return true; })()" >/dev/null \
    || fail "couldn't set $selector"
}

step "Protected pages redirect to sign-in"
browse open "$BASE_URL/" >/dev/null
expect_url "/login"

step "Sign up"
browse navigate "$BASE_URL/signup" >/dev/null
browse fill '#signup-name' 'E2E Student' >/dev/null
browse fill '#signup-email' "$EMAIL" >/dev/null
browse fill '#signup-password' "$PASSWORD" >/dev/null
click_button 'Create account'
expect_url "/"
expect_text "Nothing to plan yet"
[ "$(browse get title)" = "Today · CourseCrusher" ] && pass "page title" || fail "page title is $(browse get title)"

step "Add a course and a class time"
browse navigate "$BASE_URL/courses" >/dev/null
expect_text "Add a course"
browse fill '#course-code' 'eecs 445' >/dev/null
browse fill '#course-name' 'Machine Learning' >/dev/null
click_button 'Add course'
expect_text "EECS 445 · Machine Learning"
click_button 'Add class time'
browse fill '#meeting-location' 'Chrysler 220' >/dev/null
set_value '#meeting-start' '06:00'
set_value '#meeting-end' '07:00'
for day in Mon Tue Wed Thu Fri Sat Sun; do click_button "$day"; done
click_button 'Save class time'
expect_text "Mon Tue Wed Thu Fri Sat Sun 6:00 – 7:00 AM · Chrysler 220"

step "Name the course the way calendar events do"
browse fill 'input[aria-label="Calendar name for EECS 445"]' 'ML' >/dev/null
click_button 'Add name'
expect_text "Google events whose names include EECS 445, Machine Learning, ML are labelled EECS 445."
browse click 'button[role="radio"][aria-label="rose"]' >/dev/null
sleep 2
[ "$(browse eval "document.querySelector('button[role=radio][aria-label=rose]').getAttribute('aria-checked')")" = "true" ] && pass "course color set to rose" || fail "course color didn't change"

step "Break down an assignment"
browse navigate "$BASE_URL/breakdown" >/dev/null
expect_text "Break down a new assignment"
if [ "${CANVAS_SAMPLES:-0}" = "1" ]; then
  step "Load and review Canvas samples"
  click_button 'Load Canvas samples'
  expect_text 'Sample assignment'
  browse eval "(() => { const s = document.querySelector('#canvas-sample'); s.value = '1003'; s.dispatchEvent(new Event('change', { bubbles: true })); return true; })()" >/dev/null
  expect_text 'This sample has no description'
  click_button 'Break down assignment'
  expect_text 'Paste the assignment description first.'
  browse eval "(() => { const s = document.querySelector('#canvas-sample'); s.value = '1001'; s.dispatchEvent(new Event('change', { bubbles: true })); return true; })()" >/dev/null
  expect_text 'Sample loaded.'
  [ "$(browse eval "new Date(document.querySelector('#bd-due').value).getTime() > Date.now()")" = "true" ] || fail "sample due date"
  [ "$(browse eval "document.querySelector('#assignment-input').value.includes('<p>')")" = "false" ] || fail "raw HTML in preview"
  click_button 'Break down assignment'
  expect_text 'Agent breakdown — 5 subtasks, 3h 20m total'
  browse eval "(() => { const s = document.querySelector('#canvas-sample'); s.value = '1002'; s.dispatchEvent(new Event('change', { bubbles: true })); return true; })()" >/dev/null
  expect_no_text 'Agent breakdown —'
  [ "$(browse eval "document.querySelector('#bd-due').value")" = "" ] || fail "old due date remained"
fi

set_value '#bd-title' 'Project 2'
set_value '#bd-due' '2030-01-15T23:59'
set_value '#assignment-input' 'Project 2: implement logistic regression from scratch. Submit train.py and a short report with a learning-rate ablation.'

step "The draft survives adding a course on Courses"
go_to /courses
expect_text "Add a course"
browse fill '#course-code' 'eecs 482' >/dev/null
click_button 'Add course'
expect_text "EECS 482"
go_to /breakdown
expect_text "Break down a new assignment"
expect_value '#bd-title' 'Project 2'
expect_value '#bd-due' '2030-01-15T23:59'
expect_eval "document.querySelector('#assignment-input').value.startsWith('Project 2: implement')" "true" "description kept"
expect_eval "[...document.querySelectorAll('#bd-course option')].map(o => o.textContent).join(',')" "EECS 445,EECS 482" "course options"
expect_course "EECS 445"

step "Add a course without leaving Breakdown"
click_button 'New course'
browse fill '#new-course' 'eecs 492' >/dev/null
click_button 'Add course'
expect_course "EECS 492"
expect_eval "document.querySelector('#new-course') === null" "true" "new-course field closed"
browse eval "(() => { const s = document.querySelector('#bd-course'); s.value = [...s.options].find(o => o.textContent === 'EECS 445').value; s.dispatchEvent(new Event('change', { bubbles: true })); return true; })()" >/dev/null
expect_course "EECS 445"
expect_value '#bd-title' 'Project 2'

click_button 'Break down assignment'
expect_text "Agent breakdown — 5 subtasks, 3h 20m total"
expect_text "of buffer"
expect_text "Deep Work kept off late nights"

step "Review the subtasks; they survive a look at Today"
browse click 'button[aria-label="Include Proofread and submit to Canvas"]' >/dev/null
expect_text "Add 4 to plan"
go_to /
expect_no_text "Agent breakdown —"
go_to /breakdown
expect_text "Agent breakdown — 5 subtasks, 3h 20m total"
expect_text "Add 4 to plan"
expect_text "of buffer"
expect_course "EECS 445"

step "Add them to the plan"
click_button 'Add 4 to plan'
expect_text "Added 4 subtasks to your plan."
expect_value '#bd-title' ''
expect_value '#assignment-input' ''

step "Today shows the agent's pick"
browse navigate "$BASE_URL/" >/dev/null
expect_text "Set up train.py skeleton and data loader"
expect_text "Why now:"
click_button 'Start 35-min focus'
expect_text "Focus block running"
click_button 'Mark done'
expect_no_text "Set up train.py skeleton and data loader"
expect_text "Implement the gradient descent loop"

step "The calendar on Today shows the week"
expect_text "Calendar"
expect_text "This week"
[ "$(browse eval "document.querySelectorAll('[data-kind=class]').length")" -ge 1 ] && pass "class times drawn on the calendar" || fail "no class times on the calendar"
[ "$(browse eval "document.querySelectorAll('[data-kind=class][data-color=rose]').length")" -ge 1 ] && pass "class times use the course color" || fail "class times aren't in the course color"
[ "$(browse eval "document.querySelectorAll('[data-kind=task]').length")" -ge 1 ] && pass "planned blocks drawn on the calendar" || fail "no planned blocks on the calendar"
today_columns() { browse eval "document.querySelectorAll('[data-today=true]').length"; }
[ "$(today_columns)" = "1" ] && pass "today is highlighted" || fail "today isn't highlighted"
click_button '›'
sleep 2
[ "$(today_columns)" = "0" ] && pass "next week has no today column" || fail "next week still shows today"
click_button 'This week'
sleep 2
[ "$(today_columns)" = "1" ] && pass "back to this week" || fail "didn't return to this week"

step "The week plan lists the remaining steps and the class"
browse navigate "$BASE_URL/plan" >/dev/null
expect_text "Run the learning-rate ablation and save loss curves"
expect_text "EECS 445 Lecture"

step "Discard a Breakdown draft"
go_to /breakdown
browse fill '#assignment-input' 'Lab 4 report: damped pendulum' >/dev/null
click_button 'Discard draft'
expect_value '#assignment-input' ''
browse fill '#assignment-input' 'Unsaved draft from the first account' >/dev/null

step "Protected hours and sign out"
go_to /settings
expect_text "Protected hours"
browse fill '#block-label' 'Dinner & gym' >/dev/null
click_button 'Add'
expect_text "Dinner & gym is now protected."
click_button 'Sign out'
expect_url "/login"

step "A draft doesn't carry over to the next account"
go_to /signup
browse fill '#signup-name' 'Second Student' >/dev/null
browse fill '#signup-email' "e2e-${STAMP}-second@coursecrusher.test" >/dev/null
browse fill '#signup-password' "$PASSWORD" >/dev/null
click_button 'Create account'
expect_url "/"
go_to /breakdown
expect_text "Break down a new assignment"
expect_value '#assignment-input' ''
go_to /settings
click_button 'Sign out'
expect_url "/login"
browse navigate "$BASE_URL/plan" >/dev/null
expect_url "/login"

printf '\nAll end-to-end checks passed.\n'
