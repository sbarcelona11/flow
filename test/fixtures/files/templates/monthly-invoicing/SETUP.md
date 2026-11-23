# Setup

Install projectx-api and invoicing-api (the installer does it) and bind their secrets. Set the customer and the period in the step arguments. The idempotency key goes in the body, which works only if the invoicing API accepts it there.
