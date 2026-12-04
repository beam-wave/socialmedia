defmodule Socialmedia.Repo.Migrations.ReelsByDefault do
  use Ecto.Migration

  # Reels reach more people than photo posts, so every channel makes a reel
  # (and no photo post) unless its settings say otherwise.
  def up do
    alter table(:channels) do
      modify :make_post, :boolean, null: false, default: false
      modify :make_reel, :boolean, null: false, default: true
    end

    execute "UPDATE channels SET make_post = false, make_reel = true"
  end

  def down do
    alter table(:channels) do
      modify :make_post, :boolean, null: false, default: true
      modify :make_reel, :boolean, null: false, default: false
    end
  end
end
