# Gemini images

> **Not verified against the live service.** This package was written from Google's public documentation and checked by Flow's
> package validator, but nobody has called the real API with it yet. See SETUP.md, "To verify", before relying on it.

Generate an image from a text prompt in a workflow with Google's Gemini image model (also called Nano Banana). The picture is kept as the step's
file, `image.png`, marked **AI-generated** on the run page. It is a REST connector you install per project.

## Connectors

- **Gemini**: `https://generativelanguage.googleapis.com`

The connector signs in with a Gemini API key from Google AI Studio, sent in the `x-goog-api-key` header. The package carries no key: you type it when you install.
For client work use a key from a billing-enabled Google Cloud project: on the free tier Google may use your prompts and images to improve its products.

## Operations

Effects: `read` changes nothing; `write` changes data or costs money, and is how a POST is treated; `send` reaches people.

| Operation | Call | Effect | Cost | Block |
|---|---|---|---|---|
| `generate_image` | `POST /v1beta/models/{model}:generateContent` | write | 4 cents per call (estimate, not verified) | `aixle-connectors/gemini-generate-image@1` |

The block has no input ports. Type the model id (for example `gemini-2.5-flash-image`) and the prompt in the block's settings once per step; the prompt accepts
`{{output:<step id>:<file>}}` to use what an earlier step wrote.

## Known limits

- One image per step. If Google sends more, the first is kept and the others are dropped.
- PNG, JPEG or WebP only, in an answer of up to 20 MB. Anything else, or a payload that is not a valid image, fails the step and stores nothing.
- 10 calls per 60 seconds per connector. A call over the limit waits for a free slot and is sent a little later; if Google then takes too long, the step ends "outcome unknown" and is not sent again.
- A prompt Google refuses, or an answer with only text, fails the step with Google's reason; the call is still counted and may be billed.
- Google says images made by Gemini carry a SynthID watermark (not verified here). Nothing is added to a post a workflow publishes.
- The model id is yours to keep current: Google renames and retires image models. When it does, change the id in the step; no new package version is needed.

Not verified against the live service.
