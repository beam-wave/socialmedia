defmodule Socialmedia.Workers.Produce do
  @moduledoc """
  Makes one post: runs the agent and the renderer (or only the renderer after
  the admin edited the slide data), then uploads it to S3 for a Pull.
  One job per click, and only one runs at a time, even across servers. A fixture
  run returns every match that day: the first fills this post, and each of
  the others gets its own post and a render-only job.
  """
  use Oban.Worker,
    queue: :claude,
    max_attempts: 2,
    unique: [keys: [:post_id], period: :infinity, states: :incomplete]

  require Logger
  alias Socialmedia.{Agent, Content, Posts, Repo}
  alias Socialmedia.Content.{Matches, Renderer, Work}

  def enqueue(post, opts \\ []),
    do: %{post_id: post.id, render_only: opts[:render_only] || false} |> new() |> Oban.insert()

  @impl Oban.Worker
  def timeout(_job), do: Application.get_env(:socialmedia, :claude_timeout_ms) + :timer.minutes(5)

  # The `claude` queue runs one job per server; this lock makes it one at a
  # time across every server on this database (e.g. Docker and a local one).
  @lock 727_001
  @busy_retry_seconds 30

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"post_id" => id}} = job) do
    # A stale job (post deleted or no longer being made) ends without waiting its turn
    case Posts.get_post(id) do
      nil -> {:cancel, :post_deleted}
      %{status: "creating"} -> with_lock(job)
      post -> {:cancel, "post is #{post.status}, not creating"}
    end
  end

  defp with_lock(job) do
    Repo.checkout(
      fn ->
        case Repo.query!("SELECT pg_try_advisory_lock($1)", [@lock]).rows do
          [[true]] ->
            try do
              make(job)
            after
              Repo.query!("SELECT pg_advisory_unlock($1)", [@lock])
            end

          _ ->
            {:snooze, @busy_retry_seconds}
        end
      end,
      timeout: :infinity
    )
  end

  defp make(%Oban.Job{args: %{"post_id" => id} = args, attempt: attempt, max_attempts: max}) do
    case Posts.get_post(id) do
      %{status: "creating"} = post ->
        post = Repo.preload(post, :parent)
        kind = if args["render_only"] && post.data, do: "render", else: "generate"

        work = %{
          Work.from_post(post, kind, Posts.recent_data(post.channel, 20))
          | used_words: Posts.used_words(post.channel, post.id)
        }

        out = Path.join([System.tmp_dir!(), "socialmedia-render", post.content_key])

        try do
          case produce(work, out, post.formats || ["post"]) do
            {:ok, result} ->
              {:ok, uploaded} = Content.upload(post, result)
              # Added only after the first one is up, so a retry can't add them twice
              Content.add_fixtures(uploaded, result[:more] || [], post.scheduled_at, result)
              :ok

            {:skip, notes, _retry_after} ->
              Posts.fail(post, "Agent skipped: #{notes}")
              :ok

            {:error, reason} when attempt < max ->
              Logger.warning("post #{post.id} attempt #{attempt} failed: #{reason}")
              {:error, reason}

            {:error, reason} ->
              Posts.fail(post, reason)
              {:cancel, reason}
          end
        after
          File.rm_rf(out)
        end

      nil ->
        {:cancel, :post_deleted}

      post ->
        {:cancel, "post is #{post.status}, not creating"}
    end
  end

  defp produce(%Work{kind: "generate"} = work, out, formats) do
    with {:ok, gen} <- Agent.generate(work),
         [data | more] <- split(work, gen.data),
         {:ok, rendered} <- render(work.channel, data, out, formats) do
      {:ok,
       Map.merge(rendered, %{data: data, more: more, sources: gen.sources, notes: gen.notes})}
    else
      [] -> {:skip, "No relevant match starts on #{day(work)} (#{work.channel.timezone})", nil}
      other -> other
    end
  end

  defp produce(%Work{kind: "render", data: data} = work, out, formats) do
    with {:ok, rendered} <- render(work.channel, data, out, formats) do
      {:ok, Map.put(rendered, :data, data)}
    end
  end

  # The photo post's slides and/or the reel's video, from the same data.
  # render/3 clears `out`, so the slides come first and the reel records into out/reel.
  defp render(channel, data, out, formats) do
    with {:ok, photo} <- photo(channel, data, out, "post" in formats),
         {:ok, reel} <- reel(channel, data, out, "reel" in formats) do
      {:ok,
       %{
         slides: photo[:slides] || [],
         caption: photo[:caption] || reel[:caption],
         video: reel[:video],
         cover: reel[:cover]
       }}
    end
  end

  defp photo(_channel, _data, out, false) do
    File.rm_rf!(out)
    File.mkdir_p!(out)
    {:ok, %{}}
  end

  defp photo(channel, data, out, true), do: Renderer.render(channel, data, out)

  defp reel(_channel, _data, _out, false), do: {:ok, %{}}

  defp reel(channel, data, out, true) do
    if Renderer.reel_ready?(channel.template_dir),
      do: Renderer.record(channel, data, out),
      else: {:error, "template #{channel.template_dir} has no animated version for a reel"}
  end

  # A fixture run can return all of the day's matches; keep the ones that start on the chosen day
  defp split(%Work{post_type: "fixture"} = work, data),
    do:
      data
      |> Matches.split_fixtures()
      |> Enum.filter(&Matches.on_day?(&1, day(work), work.channel.timezone))

  defp split(_work, data), do: [data]

  defp day(%Work{scheduled_at: at, channel: %{timezone: tz}}),
    do: at |> DateTime.shift_zone!(tz) |> DateTime.to_date()
end
