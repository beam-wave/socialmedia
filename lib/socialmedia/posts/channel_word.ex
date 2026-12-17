defmodule Socialmedia.Posts.ChannelWord do
  @moduledoc """
  A word a word-of-the-day channel has taught. Rows are written by the
  `posts_channel_words` database trigger from `posts.data`, never by the app,
  and a word is unique per channel (by `key`: lowercase letters and digits).
  """
  use Ecto.Schema

  schema "channel_words" do
    field :word, :string
    field :key, :string
    field :used_on, :date
    belongs_to :channel, Socialmedia.Channels.Channel
    belongs_to :post, Socialmedia.Posts.Post

    timestamps(type: :utc_datetime)
  end
end
