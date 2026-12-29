# Voyage review MCP server

Lets a coding agent read the review queue and a submission while you review. It can't change anything.

## Setup

1. Sign in to Voyage with a reviewer account and create an API key in Settings.
2. Install the gems:

       BUNDLE_GEMFILE=mcp/Gemfile bundle install

3. Put the key in your shell's environment as `VOYAGE_API_KEY`. Don't write it into a file in this repository.
4. Add the server to your agent. For Claude Code, from the repository root:

       claude mcp add voyage-review --env VOYAGE_API_KEY="$VOYAGE_API_KEY" -- ruby "$PWD/mcp/server.rb"

   This stores the key in your own Claude Code configuration, outside the repository.

## Configuration

- `VOYAGE_URL`: defaults to `http://localhost:3000`. Anything not on this machine must use https.
- `VOYAGE_API_KEY`: your own key. It stops working as soon as your reviewer role is removed.

## Tools

- `list_queue`: the waiting submissions, with optional `page`, `type`, `platform`, `ship`, `sort` and `group`.
- `get_project`: one submission by `id`.

Text that participants wrote is wrapped in `<untrusted-…>` tags. The repository is only linked: the server never
clones or runs it. The API allows 60 requests a minute per key.
