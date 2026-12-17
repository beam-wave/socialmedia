defmodule Socialmedia.UsedWordsTest do
  use Socialmedia.DataCase, async: false
  use Oban.Testing, repo: Socialmedia.Repo
  import Socialmedia.Fixtures
  alias Socialmedia.{Agent, Content, Posts, Repo}
  alias Socialmedia.Content.Work

  setup do
    File.rm_rf!(Socialmedia.Storage.Local.root())
    :ok
  end

  defp word_post(ch, word, n) do
    at = DateTime.utc_now() |> DateTime.add(n * 86_400) |> DateTime.truncate(:second)
    {:ok, post} = Content.create(ch, %{post_type: "word", scheduled_at: at})
    data = %{"days" => [%{"style" => "wotd", "words" => [%{"word" => word}]}]}
    post |> Ecto.Changeset.change(data: data) |> Repo.update!()
  end

  defp out(word), do: %{"post" => %{"days" => [%{"words" => [%{"word" => word}]}]}}

  test "lists every word the channel used, beyond the recent window, except rejected posts" do
    ch = channel()
    words = for n <- 1..25, do: "Word#{n}"
    posts = for {w, n} <- Enum.with_index(words, 1), do: word_post(ch, w, n)
    {:ok, _} = Posts.reject(List.last(posts))

    used = Posts.used_words(ch)
    assert length(used) == 24
    assert "Word1" in used
    refute "Word25" in used
    refute "Word3" in Posts.used_words(ch, Enum.at(posts, 2).id)
  end

  test "the table keeps the first post's word, and deleting that post frees it" do
    ch = channel()
    first = word_post(ch, "Unbothered", 1)
    again = word_post(ch, "unbothered", 2)

    assert [%{post_id: post_id}] = Repo.all(Socialmedia.Posts.ChannelWord)
    assert post_id == first.id

    {:ok, _} = Posts.delete_post(first)
    assert Posts.used_words(ch) == []
    {:ok, _} = Posts.reject(again)
    {:ok, _} = Posts.restore(Posts.get_post!(again.id))
    assert Posts.used_words(ch) == ["unbothered"]
  end

  test "the prompt names the used words and a repeat is rejected" do
    ch = channel()
    _ = word_post(ch, "Glow-up", 1)
    post = word_post(ch, "Placeholder", 2) |> Repo.preload([:channel, :parent])

    work = %{Work.from_post(post, "generate", []) | used_words: Posts.used_words(ch, post.id)}
    assert Agent.build_prompt(work) =~ "Never use any of them again"
    assert Agent.build_prompt(work) =~ "Glow-up"

    assert {:error, msg} = Agent.fresh_words(work, out("glow up"))
    assert msg =~ "glow up"
    assert :ok = Agent.fresh_words(work, out("Unbothered"))
  end
end
