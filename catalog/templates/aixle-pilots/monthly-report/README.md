# Monthly report

> **Not verified against the live services yet.** The four connector packages this template uses were written from the
> providers' documentation and have not been run against real accounts (the P16a verification rows for Google Analytics 4,
> Search Console, Google Docs and Slack are pending). Run it once on a test client before trusting it with a real one.

Once a month, for one client at a time: pull last month and the month before from Google Analytics 4 and Search Console, work
out the totals and the change, have an agent write a short KPI narrative, ask your account manager to review (and edit) it, put
it in a new Google Doc and, when a channel is given, post the link to Slack.

> **The chain is the author's inference.** It was assembled from the pilot brief (GA4 and Search Console, then a narrative with
> a review, then a Doc and a Slack note) and is awaiting confirmation. HubSpot is left out on purpose.

## What it does

1. **GA4 top pages**, **GA4 totals** and **Search Console** run side by side. GA4 is asked twice: the top pages are the 10 pages
   of last month with the most sessions (one date range, ordered by sessions), and the totals come from a second request with
   no dimension, the same two date ranges and the metrics sessions, users and conversions, which gives the real totals of each
   month. Search Console returns the top 10 search queries of last month.
2. **Total the months** and **Compute the KPIs** (two Transforms) take the totals from the second GA4 request, work out the
   percentage change, and list the top pages and queries with their figures. A change is `null` when the earlier month's
   figure is zero.
3. **KPI narrative** (the built-in block): an agent writes the narrative, then the **Account manager** reviews it, can edit it
   or ask for another version.
4. **Create the Google Doc**, then **Add the report to the Doc**.
5. **Post to Slack** after the approval and the Doc. With no channel the step fails and its `on_failure: skip` setting skips it,
   so the run goes on to its end.

The months come from the schedule: last month and the month before, by the schedule's time zone. A manual run gets the same
dates for the current moment.

## One client per run

The install asks for one client. To report on another, press **Run** on the workflow and change **Client**, **GA4 property id**,
**Search Console property** and, if needed, **Slack channel id** in the run form. Each run reports on the client it is given.

## What it leaves for you

- Reviewers for the approval (the role is named **Account manager**), on the install's checklist.
- Connections to Google Analytics 4, Search Console, Google Docs and Slack: the apps the workflow's steps call. The schedule stays
  off until each is connected. Slack is on the list even though the note is optional: if you never want the Slack note, archive
  the Slack connector (Connectors > REST APIs) and its item leaves the checklist. Google Drive ships in the Docs package but
  no step calls it, so it is not on the list.
- A schedule (`0 7 3 * *`, UTC) that is installed **switched off**. Set your time zone on the workflow's Triggers tab and turn it
  on when the checklist is done. It runs on the 3rd, not the 1st, because GA4 and Search Console data for the last days of a
  month arrives a day or two late; on the 1st the month would look lower than it was.

See SETUP.md.

## Known limits

- The Doc gets the narrative as plain text at the top; there is no styling or chart.
- The percentage change is `null` when the earlier month's figure is zero. It is rounded to one decimal.
- A month with no GA4 data at all (a property that was only just created) still reports: the totals ask GA4 for empty rows, so
  that month reads as zero.
- A manual run on the 1st or 2nd reports figures that are still incomplete for the same reason as above.
- Slack needs the bot invited to the channel (`/invite @your-app`).
