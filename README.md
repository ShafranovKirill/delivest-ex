# Delivest

Requires Elixir `~> 1.19.5` and Erlang/OTP 28 (pinned to 28.4.2 in `.tool-versions`). Upgrade older Elixir environments before compiling the server with Relix.

To start your Phoenix server:

- Run `mix setup` to install and setup dependencies
- Start Phoenix endpoint with `mix phx.server` or inside IEx with `iex -S mix phx.server`

Now you can visit [`localhost:4000`](http://localhost:4000) from your browser.

Ready to run in production? Please [check our deployment guides](https://phoenix.hexdocs.pm/deployment.html).

## Learn more

- Official website: https://www.phoenixframework.org/
- Guides: https://phoenix.hexdocs.pm/overview.html
- Docs: https://phoenix.hexdocs.pm
- Forum: https://elixirforum.com/c/phoenix-forum
- Source: https://github.com/phoenixframework/phoenix

Run `mix delivest.create_admin` to create the first administrator. Set `ADMIN_LOGIN` to choose the login and `ADMIN_PASSWORD` to supply a password. Without `ADMIN_PASSWORD`, the command prints a generated password once. An existing administrator keeps their password.

Run `mix delivest.create_branch` to create a branch.
