# Setup: Gemini images

> **Not verified against the live service.** Check the "To verify" list below with a test key before using it on real data.

## If the first call fails

The endpoint and the request and answer shapes were written from documentation and never checked with a live call; the fixtures this package is tested with were
written in an assumed shape, not captured from Google. Google's current image docs describe a different endpoint (`POST /v1beta/interactions`), which is the main
suspect, not a fact:

- A 404, or a 400 about an unknown field: the package probably needs a new version. Report it; do not retry.
- A 400 that names the model: the model id. Check the current id at [aistudio.google.com/docs](https://aistudio.google.com/docs).
- A 401 or 403: the key, or billing on its Google Cloud project.

Make the first call with a test key from a billing-enabled project.

## 1. Create an API key at Google

1. Open [Google AI Studio](https://aistudio.google.com/apikey) and create an API key (**Get API key**).
2. For client work, create it in a Google Cloud project that has billing enabled. On the free tier Google may use your prompts and images to improve its products.
3. Image generation is billed per image, so set a budget alert in Google Cloud.

## 2. Secrets

The package asks for one secret when you install it. Type the value, or pick an existing Config Item that holds it:

- `GEMINI_API_KEY`: A Gemini API key from Google AI Studio. For client work, use a key from a billing-enabled Google Cloud project: on the free tier Google may use your prompts and images to improve its products.

Never put this value in a workflow, a step or a file.

## 3. Install and use

1. **Templates** > Gemini images > **Install**, into a project. **Install for review** leaves the connector, its operation and its block switched off until
   someone approves them on the install's checklist; **Install and enable** approves them as you.
2. Add **Generate an image** to a workflow from the Blocks panel. In its settings type the model id (`gemini-2.5-flash-image`, deprecated by Google, shuts down 2027-03-15; newer ids not verified here) and the prompt.
3. The step's file is `image.png`. Only file inputs can read it.

## To verify

Facts checked against Google's documentation on 2026-11-30 (a docs fetch, not a live call):

- Request header `x-goog-api-key`: verified. The current docs show `x-goog-api-key: $GEMINI_API_KEY` (https://aistudio.google.com/docs/image-generation).
- Model id `gemini-2.5-flash-image`: listed (https://aistudio.google.com/docs/models/gemini-2.5-flash-image) but marked legacy and deprecated, shutting down on 2027-03-15 (https://aistudio.google.com/docs/pricing), which recommends gemini-3.1-flash-lite-image. Newer ids named on the image page: `gemini-nano-banana-2.1`, `gemini-3.1-flash-image`, `gemini-3-pro-image`. Ids are kept as the user's typed setting.
- Price: about $0.039 per image on the standard paid tier for gemini-2.5-flash-image (https://aistudio.google.com/docs/pricing), so `cost_cents` is 4, and that holds only for gemini-2.5-flash-image. The price of any newer model was not read.
- SynthID: "All generated images include a SynthID watermark" (https://aistudio.google.com/docs/image-generation).
- Free tier: requests may be used to improve Google's products, paid-tier requests are not (https://aistudio.google.com/docs/pricing). The billing note on the secret is based on this.

Review due: gemini-2.5-flash-image shuts down on 2027-03-15. Review this package, its model id and its price before then.

Not verified (keep as unverified defaults; run these with a test key, following docs/operations/rest-connector-acceptance.md in the Flow repository):

- [ ] Endpoint `POST https://generativelanguage.googleapis.com/v1beta/models/<model>:generateContent`. The image page we could read now documents a different endpoint (`POST /v1beta/interactions`, with `input`, `response_format` and `steps`). `generateContent` for image models was seen only in secondary sources (Vertex AI and Firebase docs, community adapters), not in Google's Gemini API reference. If Google retires it for image models, this package needs a new version.
- [ ] Request body: `contents[0].parts[0].text`, `generationConfig.responseModalities` (`IMAGE`, `TEXT`) and `generationConfig.imageConfig.aspectRatio` (Vertex docs show `"responseModalities": ["TEXT", "IMAGE"]` and `"aspectRatio": "16:9"`). The aspect ratio is only pattern-checked because the list of accepted ratios per model was not verified. `imageSize` is left out: the docs show it only for Gemini 3 image models.
- [ ] Response shape: `candidates[0].content.parts[*].inlineData.{mimeType,data}` with a text part possibly first (REST casing is camelCase; SDKs read `inline_data` in Python). The fixtures in test/fixtures/files/gemini/ are written in this shape, not captured from a real answer.
- [ ] Refusals: `promptFeedback.blockReason` and `candidates[0].finishReason` (for example `SAFETY`, `IMAGE_SAFETY`, `STOP` with text only). The values were not found in the docs read.
- [ ] The price per image of any model you switch to: the budget estimate (`cost_cents` 4) is only for gemini-2.5-flash-image, so a pricier model is undercounted.
- [ ] A 400 for an unknown model names it.
- [ ] A 429 fails the step with Google's message and is not retried.
- [ ] The key never appears in a step output, an error or the logs (acceptance checklist section 5).
- [ ] The image Google returns is PNG, JPEG or WebP, about 15 MB at most (an answer of up to 20 MB).
