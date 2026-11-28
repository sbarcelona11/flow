# Demo test connector

A ready-made REST connector, **Demo posts API (JSONPlaceholder)**, so you can try **Blocks -> New block**
end to end on a local instance. It points at `https://jsonplaceholder.typicode.com`, a public test API
with fake posts and no sign-in. It calls the internet: a test call or a run sends a real request to that
host, and nothing from your project goes with it.

| Operation | Call | Effect |
|---|---|---|
| `list_posts` | `GET /posts`, optional `_page` and `_limit`; reads up to 3 pages of 10 | read |
| `get_post` | `GET /posts/{id}` | read |
| `create_post` | `POST /posts` with a JSON `title`, `body` and `userId` (the API pretends to save it) | write |

```bash
docker compose exec -T web bin/rails demo:test_connector                 # into Demo Alpha
docker compose exec -T web bin/rails demo:test_connector PROJECT_ID=2    # into another project
```

The task adds the connector and its operations **waiting for review**, the way a tool proposes them. Only a
person can approve a connector, so nothing is enabled yet and the operations do not appear in the New block
dialog. The task prints the connector page and the Blocks page, for example
`http://localhost:4000/company/example/projects/1/api_connectors`.

1. Open the connector page and find **Demo posts API (JSONPlaceholder)**, marked *Waiting for review*.
2. Open its review, check what it calls (`jsonplaceholder.typicode.com`, no secret), and choose
   **Approve and enable**. This approves the connector and its three operations and enables them.
3. Open **Blocks**, choose **New block**, pick `list_posts` as the operation, give the block a label and
   choose **Review**, then **Create block**. The block is available in workflows straight away.

You can run the task as often as you like. It finds the connector by name, adds an operation that is
missing, and leaves everything else as it is, including a connector you have already approved. It uses the
same code as the Add a REST service wizard, so every connector and operation rule applies. It refuses to run
outside development and test.
