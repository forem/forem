<div align="center">
  <h1>Forem 🌱</h1>
  <strong>For Empowering Community</strong>
</div>
<br>
<p align="center">
  <a href="https://github.com/forem/forem/actions/workflows/ci.yml"><img src="https://github.com/forem/forem/actions/workflows/ci.yml/badge.svg" alt="Build Status"></a><a href="https://github.com/forem/forem/actions/workflows/cd.yml"><img src="https://github.com/forem/forem/actions/workflows/cd.yml/badge.svg" alt="Build Status"></a><img src="https://img.shields.io/github/commit-activity/w/forem/forem" alt="GitHub commit activity"><a href="https://github.com/forem/forem/issues?q=is%3Aissue+is%3Aopen+label%3A%22ready+for+dev%22"><img src="https://img.shields.io/github/issues/forem/forem/ready%20for%20dev" alt="GitHub issues ready for dev"></a>
</p>

Welcome to the [Forem](https://forem.com) codebase, the platform that powers
[dev.to](https://dev.to). We are so excited to have you. With your help, we can
build out Forem’s usability, scalability, and stability to better serve our
communities.

## What is Forem?

Forem is open source software for building communities. Communities for your
peers, customers, fanbases, families, friends, and any other time and space
where people need to come together to be part of a collective.
[See our announcement post](https://dev.to/devteam/for-empowering-community-2k6h)
for a high-level overview of what Forem is.

[dev.to](https://dev.to) (or just DEV) is hosted by Forem. It is a community of
software developers who write articles, take part in discussions, and build
their professional profiles. We value supportive and constructive dialogue in
the pursuit of great code and career growth for all members. The ecosystem spans
from beginner to advanced developers, and all are welcome to find their place
within our community. ❤️

## Table of Contents

- [What is Forem?](#what-is-forem)
- [Table of Contents](#table-of-contents)
- [Contributing](#contributing)
- [Getting Started](#getting-started)
  - [Local Development with Flox](#local-development-with-flox)
  - [Installation Documentation](#installation-documentation)
  - [Launching in a Cloud Dev Environment](#launching-in-a-cloud-dev-environment)
- [Developer Documentation](#developer-documentation)
- [Deployment with Kamal 2](#deployment-with-kamal-2)
- [Vulnerability Disclosure](#vulnerability-disclosure)
- [Acknowledgements](#acknowledgements)
- [License](#license)


## Contributing

We welcome pull requests on any issue, regardless of its current status, if it provides a fix or improvement. While we cannot guarantee that every PR will be merged, we value legitimate suggestions and contributions.

**All pull requests should include appropriate tests.** Our current focus is primarily on backend-related regression tests, while frontend changes may require more extensive user review.

We welcome AI-assisted pull requests but will turn away "slop" — all submissions must maintain high standards of code quality and meaningful utility.

> 🤖 **AI Agents:** Check out `AGENTS.md` for more instructions. Forem also synchronizes these rules across `.cursorrules`, `.windsurfrules`, and `.github/copilot-instructions.md` for specific IDEs and environments.

Please also check out the [Contributing to Forem guide](https://developers.forem.com/contributing-guide/forem) for more detailed guidelines.


## Getting Started

This section provides a high-level quick start guide. If you're looking for a more thorough installation guide (for example [with macOS](https://developers.forem.com/getting-started/installation/mac)), you'll want to refer to our complete [Developer Documentation](https://developers.forem.com/).

### Installation Documentation

Please see our installation guides:

- [macOS, without containers](https://developers.forem.com/getting-started/installation/mac)
- [Linux, without containers](https://developers.forem.com/getting-started/installation/linux)

We run on a [Rails](https://rubyonrails.org/) backend, and we are currently transitioning to a [Preact](https://preactjs.com/)-first frontend.

> **Prerequisites Note:** Forem now utilizes advanced AI embeddings for feed generation. You must ensure your PostgreSQL installation has the `pgvector` extension (version 0.8.0 or higher) installed to support HNSW indexing. This database extension is a **hard requirement** to migrate the database and run the app.
>
> To install `pgvector`:
> - **macOS (Homebrew):** `brew install pgvector`
> - **Linux (Debian/Ubuntu):** `sudo apt install postgresql-15-pgvector` (adjust `15` to match your installed PostgreSQL version), or compile from source following the [pgvector installation guide](https://github.com/pgvector/pgvector#installation).
>
> Providing a Gemini API key (`GEMINI_API_KEY`) to actually generate the embeddings is completely optional; if omitted, the app will continue to function normally without semantic recommendations.

A more complete overview of our stack is available in [our docs](https://developers.forem.com/technical-overview/stack).

### Launching in a Cloud Dev Environment

> [!important]
> Ona (formerly Gitpod) is closed to new signups, so it is no longer a recommended route for new contributors.

- **GitHub Codespaces:** From your fork, choose **Code → Codespaces → Create codespace**. The repository's devcontainer (`.devcontainer/`) starts PostgreSQL and Redis for you; run `bin/setup` once it opens, then `bin/startup`.
- **Dev Containers (local):** Open the repository in VS Code with the Dev Containers extension and run `bin/setup`, then `bin/startup`, in its terminal. Without VS Code, run `npx @devcontainers/cli up --workspace-folder .` (it returns to your host shell), then `npx @devcontainers/cli exec --workspace-folder . bin/setup` and `npx @devcontainers/cli exec --workspace-folder . bin/startup`. The devcontainer uses host networking; on Docker Desktop (4.34 or newer) turn on **Settings → Resources → Network → Enable host networking**, or the app will not be reachable at `localhost:3000`. On Linux, PostgreSQL and Redis bind host ports 5432 and 6379, so stop any host PostgreSQL or Redis service on those ports first.


### Local Development with Flox

With [Flox](https://flox.dev) installed, one command takes a fresh clone to a running, seeded Forem on macOS or Linux, with no Ruby, Node, PostgreSQL or Redis installed on your machine:

```bash
git clone https://github.com/forem/forem.git && cd forem && flox activate -s
```

See [docs/flox.md](docs/flox.md) for prerequisites and day-to-day commands.

### Installation Documentation

Please see our installation guides:

- [macOS, without containers](https://developers.forem.com/getting-started/installation/mac)
- [Linux, without containers](https://developers.forem.com/getting-started/installation/linux)


## Developer Documentation

[Check out our dedicated docs page for more technical documentation](https://developers.forem.com). Please note that while the documentation is a great place to start, some parts may be out of date as the project evolves.

## Deployment with Kamal 2

Forem is preconfigured with [Kamal 2](https://kamal-deploy.org/) (`v2.12+`) for zero-downtime deployments to bare-metal servers, DigitalOcean Droplets, Hetzner, AWS, GCP, or multi-node clusters.

For the full end-to-end walkthrough — including destination profiles (`managed`, `cluster`, `edge`, `staging`), S3/Spaces/R2 object storage, registry/builder options, backups, and cloud gotchas — see the [Kamal Deployment Guide](docs/kamal-deployment.md).

### Prerequisites

1. SSH access to your target Linux server(s) (Ubuntu 22.04/24.04 or Debian recommended).
2. Docker + Buildx installed on your local machine (Kamal installs Docker on target servers automatically during `setup`).
3. A domain name pointed at your server (or use `-d staging` for raw-IP HTTP testing).

### Quickstart (Single Server / DigitalOcean Droplet)

1. **Copy the environment template** and fill in your server IP, domain, and generated secrets:

   ```bash
   cp .env.kamal.example .env.kamal
   # Set KAMAL_HOST, APP_DOMAIN, SECRET_KEY_BASE (`openssl rand -hex 64`), and POSTGRES_PASSWORD
   ```

2. **Load your environment and verify the configuration**:

   ```bash
   set -a && source .env.kamal && set +a
   bundle exec kamal config
   ```

3. **Run initial setup and deploy** (uses Kamal's built-in `localhost:5555` registry, `pgvector/pgvector:pg16`, `redis:7-alpine`, Let's Encrypt HTTPS, persistent `forem_uploads`, and automatic DB initialization):

   ```bash
   # Initial server bootstrap, accessories, build, DB setup, and app boot
   bundle exec kamal setup

   # Subsequent rolling deploys
   bundle exec kamal deploy
   ```

4. **Optional hosting profiles** via Kamal destinations (`-d`):
   - `bundle exec kamal setup -d managed` — Managed PostgreSQL (`pgvector`) + Managed Redis/Valkey + Object Storage
   - `bundle exec kamal setup -d cluster` — Multi-node `web` + `job` fleet behind a Load Balancer
   - `bundle exec kamal setup -d edge` — Single node behind Cloudflare Proxy, Fastly, or a Load Balancer
   - `bundle exec kamal setup -d staging` — Raw-IP / VM preview over HTTP without DNS/TLS

For day-2 operations (`bundle exec kamal console`, `logs`, `dbc`, `migrate`), provider-specific guides, and troubleshooting, refer to [docs/kamal-deployment.md](docs/kamal-deployment.md) and the [Kamal documentation](https://kamal-deploy.org/docs/).


## Vulnerability Disclosure

Forem is the open source software which powers [DEV](https://dev.to).

We welcome security research on DEV under the terms of our
[vulnerability disclosure policy](https://dev.to/security).

## Acknowledgements

Thank you to the [Twemoji project](https://github.com/twitter/twemoji) for the
usage of their emojis.

## License

This program is free software: you can redistribute it and/or modify it under
the terms of the GNU Affero General Public License as published by the Free
Software Foundation, either version 3 of the License, or (at your option) any
later version. Please see the [LICENSE](./LICENSE.md) file in our repository for
the full text.

Like many open source projects, we require that contributors provide us with a
Contributor License Agreement (CLA). By submitting code to the Forem project,
you are granting us a right to use that code under the terms of the CLA.

Our version of the CLA was adapted from the Microsoft Contributor License
Agreement, which they generously made available to the public domain under
Creative Commons CC0 1.0 Universal.

Any questions, please refer to our
[license FAQ](https://developers.forem.com/licensing/) doc or email
support@dev.to.

<br>

<p align="center">
  <img alt="Sloan, the sloth mascot" width="250px" src="https://thepracticaldev.s3.amazonaws.com/uploads/user/profile_image/31047/af153cd6-9994-4a68-83f4-8ddf3e13f0bf.jpg">
  <br>
  <strong>Happy Coding</strong> ❤️
</p>

[⬆ Back to Top](#table-of-contents)
