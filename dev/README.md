# Local AnkiLabs visual development

This stack runs the AnkiLabs API and its supporting services locally. The
frontend runs separately through Vite, which proxies `/api` to the gateway.
Ports are bound to loopback; the stack is for local development only.

The default layout expects the app repositories beside `homelab/`. If they are
inside an `ankilabs/` directory, set `ANKILABS_REPOS_DIR` to that directory
relative to `dev/compose.yaml`:

```sh
cd ~/github/homelab
ANKILABS_REPOS_DIR=../../ankilabs docker compose -f dev/compose.yaml up -d --build
```

Wait for the services to start, then check the gateway:

```sh
curl --fail http://127.0.0.1:8000/api/v1/languages
```

In another terminal, run the frontend dev server:

```sh
cd ~/github/ankilabs/ankilabs-frontend
npm run dev -- --host 127.0.0.1
```

Open <http://127.0.0.1:5173/> in a browser to inspect the live UI. The
integrated browser can use the same local URL for visual checks.

Most AI actions use local mock models. Speech generation can call ElevenLabs
when `ELEVENLABS_API_KEY` is configured; avoid generating speech unless that
external call is intended.

To stop the API stack while preserving its database volume:

```sh
cd ~/github/homelab
ANKILABS_REPOS_DIR=../../ankilabs docker compose -f dev/compose.yaml down
```
