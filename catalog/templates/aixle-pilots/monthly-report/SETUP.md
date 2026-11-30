# Setup: Monthly report

> **Not verified against the live services yet.** Try it on a test client first.

## 1. Set up the four connector packages

The template installs these with it. Each needs an OAuth app at its provider, created once:

- Google Analytics 4: [google-analytics-4](../../aixle-connectors/google-analytics-4/SETUP.md)
- Google Search Console: [google-search-console](../../aixle-connectors/google-search-console/SETUP.md)
- Google Drive and Docs: [google-drive-docs](../../aixle-connectors/google-drive-docs/SETUP.md)
- Slack: [slack](../../aixle-connectors/slack/SETUP.md)

The three Google packages can share one Google Cloud OAuth client. Never put a client secret in a workflow or a step.

## 2. Install

1. **Templates** > Monthly report > **Install**, into a project.
2. Answer the install questions:
   - **Client name**: used in the Doc title and the Slack note. Each run can name another client.
   - **GA4 property id**: the numeric id (GA4 Admin > Property details), not the `G-` measurement id.
   - **Search Console property**: `https://www.example.com/` (with the trailing slash) or `sc-domain:example.com`.
   - **Slack channel id** (optional): for example `C0123456789`. Leave empty to skip the Slack note.
3. Type the client IDs and secrets of the OAuth apps when asked, or pick Config Items that hold them.

## 3. Finish the checklist

1. **Choose reviewers**: who approves the narrative (the **Account manager** role). Pick at least one person or team.
2. **Connect each app**: open each connector and press **Connect**. Sign in at the provider and accept the scopes. Only the apps
   the workflow calls are listed (Google Drive is not). Slack is listed even if you leave the channel empty; to skip Slack
   for good, archive the Slack connector and its item goes away.
3. Invite the Slack bot to the channel with `/invite @your-app`.
4. Run it once by hand (**Run**), with a test client. Check the Doc and the Slack note.
5. Set the time zone on the workflow's **Triggers** tab, then **turn the schedule on** from the checklist. It runs at 07:00 on the
   3rd of each month, once GA4 and Search Console have the last days of the month. The checklist will not turn it on while a connection or the reviewers are missing.

## To verify

Run these with a test account and record the results before calling the template verified:

- GA4: the per-page report returns up to 10 rows, one per page of last month, the busiest first, and the report with no
  dimension returns one row per date range with the range's name in the first dimension value (and a zero row for a month with no data).
- GA4: the Data API still accepts the `conversions` metric (Google renamed Conversions to Key events in 2024). A refused
  metric fails both GA4 steps; if so, change the metric in both and in the Total the months expression.
- Search Console: the property name is accepted as typed, and rows come back ordered by clicks.
- Docs: a new Doc is created in My Drive and the narrative lands at the top of it.
- Slack: the message posts, and with an empty channel the step fails and is skipped by its `on_failure: skip` setting, and the run still finishes.
