# Gemini images

> **Not verified against the live service.** This package was written from Google's public documentation and checked by Flow's
> package validator, but nobody has called the real API with it yet. See SETUP.md, "To verify", before relying on it.

Generate an image from a text prompt in a workflow with Google's Gemini image model (also called Nano Banana). The picture is kept as the step's
file, `image.png`, marked **AI-generated** on the run page. It is a REST connector you install per project.

## If the first call fails

The endpoint and the request and answer shapes were written from documentation and never checked with a live call; the fixtures this package is tested with were
written in an assumed shape, not captured from Google. Google's current image docs describe a different endpoint (`POST /v1beta/interactions`), which is the main
suspect, not a fact:

- A 404, or a 400 about an unknown field: the package probably needs a new version. Report it; do not retry.
- A 400 that names the model: the model id. Check the current id at [aistudio.google.com/docs](https://aistudio.google.com/docs).
- A 401 or 403: the key, or billing on its Google Cloud project.

Make the first call with a test key from a billing-enabled project.

## Connectors

- **Gemini**: `https://generativelanguage.googleapis.com`

The connector signs in with a Gemini API key from Google AI Studio, sent in the `x-goog-api-key` header. The package carries no key: you type it when you install.
For client work use a key from a billing-enabled Google Cloud project: on the free tier Google may use your prompts and images to improve its products.

## Operations

Effects: `read` changes nothing; `write` changes data or costs money, and is how a POST is treated; `send` reaches people.

| Operation | Call | Effect | Cost | Block |
|---|---|---|---|---|
| `generate_image` | `POST /v1beta/models/{model}:generateContent` | write | 4 cents per call, an estimate for gemini-2.5-flash-image only (not verified) | `aixle-connectors/gemini-generate-image@1` |

The block has no input ports. Type the model id (for example `gemini-2.5-flash-image`, deprecated by Google, shuts down 2027-03-15; newer ids not verified here) and the prompt in the block's settings once per step; the prompt accepts
`{{output:<step id>:<file>}}` to use what an earlier step wrote.

## Known limits

- One image per step. If Google sends more, the first is kept and the others are dropped.
- PNG, JPEG or WebP only, up to about 15 MB (an answer of up to 20 MB). Anything else, or a payload that is not a valid image, fails the step and stores nothing.
- 10 calls per 60 seconds per connector. A call over the limit waits for a free slot and is sent a little later; if Google then takes too long, the step ends "outcome unknown" and is not sent again.
- A prompt Google refuses, or an answer with only text, fails the step with Google's reason; the call is still counted and may be billed.
- Google says images made by Gemini carry a SynthID watermark (not verified here). Nothing is added to a post a workflow publishes.
- The model id is yours to keep current: Google renames and retires image models. When it does, change the id in the step; no new package version is needed. `gemini-2.5-flash-image`, the id this package was checked against, is deprecated by Google and shuts down on 2027-03-15; newer ids are not verified here, so review the package and its model id before then.
- The budget estimate is one fixed 4 cents per call, which is the price of `gemini-2.5-flash-image`. Another model may cost more, and the budget cap then undercounts it: there is no per-model cost yet.

Not verified against the live service.
