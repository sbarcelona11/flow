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

1. **GA4 report** and **Search Console** run side by side: sessions, users and conversions per page for last month and the
   month before (10 rows), and the top 10 search queries of last month.
2. **Compute the KPIs** (a Transform) adds up each month, works out the percentage change and lists the top pages and queries.
   The totals add up the pages GA4 returned (at most 10), so they are the top pages' totals, not the whole property's.
3. **KPI narrative** (the built-in block): an agent writes the narrative, then the **Account manager** reviews it, can edit it
   or ask for another version.
4. **Create the Google Doc**, then **Add the report to the Doc**.
5. **Post to Slack** after the approval and the Doc. With no channel the step is skipped and the run still succeeds.

The months come from the schedule: last month and the month before, by the schedule's time zone. A manual run gets the same
dates for the current moment.

## One client per run

The install asks for one client. To report on another, press **Run** on the workflow and change **Client**, **GA4 property id**,
**Search Console property** and, if needed, **Slack channel id** in the run form. Each run reports on the client it is given.

## What it leaves for you

- Reviewers for the approval (the role is named **Account manager**), on the install's checklist.
- Connections to Google Analytics 4, Search Console, Google Drive, Google Docs and Slack.
- A schedule (`0 7 1 * *`, UTC) that is installed **switched off**. Set your time zone on the workflow's Triggers tab and turn it
  on when the checklist is done.

See SETUP.md.

## Known limits

- The Doc gets the narrative as plain text at the top; there is no styling or chart.
- The percentage change is empty when last month's or the prior month's figure is zero.
- Slack needs the bot invited to the channel (`/invite @your-app`).
