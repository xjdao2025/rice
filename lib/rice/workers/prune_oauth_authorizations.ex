defmodule Rice.Workers.PruneOAuthAuthorizations do
  use Oban.Worker, queue: :default

  @impl Oban.Worker
  def perform(_job) do
    Rice.OAuthProvider.prune_expired()
    :ok
  end
end
