defmodule Socialmedia.Repo.Migrations.CreateChannelWords do
  use Ecto.Migration

  # Every word a word-of-the-day channel has taught, one row per word, so a word
  # can never be used twice on a channel (unique on channel + key). A trigger keeps
  # the table in step with posts.data, whatever path writes the post (create, pull,
  # regenerate, reject, restore); deleting a post deletes its rows.
  def up do
    create table(:channel_words) do
      add :channel_id, references(:channels, on_delete: :delete_all), null: false
      add :post_id, references(:posts, on_delete: :delete_all), null: false
      add :word, :string, null: false
      # The word reduced for comparing: lowercase letters and digits only
      add :key, :string, null: false
      add :used_on, :date
      timestamps(type: :utc_datetime)
    end

    create unique_index(:channel_words, [:channel_id, :key])
    create index(:channel_words, [:post_id])

    execute """
    CREATE FUNCTION word_key(w text) RETURNS text IMMUTABLE LANGUAGE sql AS $f$
      SELECT lower(regexp_replace(w, '[^[:alnum:]]', '', 'g'))
    $f$
    """

    execute """
    CREATE FUNCTION sync_channel_words() RETURNS trigger LANGUAGE plpgsql AS $f$
    BEGIN
      DELETE FROM channel_words WHERE post_id = NEW.id;
      IF NEW.status <> 'rejected' AND NEW.data IS NOT NULL
         AND jsonb_typeof(NEW.data -> 'days') = 'array' THEN
        INSERT INTO channel_words (channel_id, post_id, word, key, used_on, inserted_at, updated_at)
        SELECT NEW.channel_id, NEW.id, w ->> 'word', word_key(w ->> 'word'),
               (NEW.scheduled_at AT TIME ZONE 'UTC' AT TIME ZONE 'Asia/Kolkata')::date, now(), now()
        FROM jsonb_array_elements(NEW.data -> 'days') d,
             jsonb_array_elements(CASE WHEN jsonb_typeof(d -> 'words') = 'array'
                                       THEN d -> 'words' ELSE '[]'::jsonb END) w
        WHERE coalesce(word_key(w ->> 'word'), '') <> ''
        ON CONFLICT (channel_id, key) DO NOTHING;
      END IF;
      RETURN NEW;
    END
    $f$
    """

    execute """
    CREATE TRIGGER posts_channel_words
    AFTER INSERT OR UPDATE OF data, status ON posts
    FOR EACH ROW EXECUTE FUNCTION sync_channel_words()
    """

    # Backfill: oldest post keeps a word that was used more than once
    execute """
    INSERT INTO channel_words (channel_id, post_id, word, key, used_on, inserted_at, updated_at)
    SELECT p.channel_id, p.id, w ->> 'word', word_key(w ->> 'word'),
           (p.scheduled_at AT TIME ZONE 'UTC' AT TIME ZONE 'Asia/Kolkata')::date, now(), now()
    FROM posts p,
         jsonb_array_elements(p.data -> 'days') d,
         jsonb_array_elements(CASE WHEN jsonb_typeof(d -> 'words') = 'array'
                                   THEN d -> 'words' ELSE '[]'::jsonb END) w
    WHERE p.status <> 'rejected' AND jsonb_typeof(p.data -> 'days') = 'array'
      AND coalesce(word_key(w ->> 'word'), '') <> ''
    ORDER BY p.scheduled_at, p.id
    ON CONFLICT (channel_id, key) DO NOTHING
    """
  end

  def down do
    execute "DROP TRIGGER posts_channel_words ON posts"
    execute "DROP FUNCTION sync_channel_words()"
    execute "DROP FUNCTION word_key(text)"
    drop table(:channel_words)
  end
end
