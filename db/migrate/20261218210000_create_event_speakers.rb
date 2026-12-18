class CreateEventSpeakers < ActiveRecord::Migration[8.0]
  def change
    create_table :event_speakers do |t|
      t.references :event, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :user, null: true, foreign_key: { on_delete: :nullify }, index: false
      t.string :display_name, limit: 150, null: false
      t.string :role, limit: 64
      t.integer :position, default: 0, null: false
      t.integer :status, default: 0, null: false
      t.decimal :match_confidence, precision: 4, scale: 3
      t.string :source_speaker_key, limit: 128

      t.timestamps

      t.index %i[event_id position id], name: "index_event_speakers_on_event_id_position_and_id"
      t.index %i[user_id status], where: "user_id IS NOT NULL",
                                  name: "index_event_speakers_on_user_id_and_status"
      t.index %i[event_id user_id], unique: true, where: "user_id IS NOT NULL",
                                    name: "index_event_speakers_on_event_id_and_user_id"
      t.check_constraint "position >= 0", name: "event_speakers_position_non_negative"
      t.check_constraint "match_confidence IS NULL OR (match_confidence >= 0 AND match_confidence <= 1)",
                         name: "event_speakers_match_confidence_range"
    end
  end
end
