class CreateBookingEventsImmutability < ActiveRecord::Migration[8.1]
  # The audit trail is append-only at the database level (domain §9).
  # `fx` versions the function and trigger alongside the schema.
  def up
    create_function :booking_events_immutable, sql_definition: <<~SQL
      CREATE OR REPLACE FUNCTION booking_events_immutable() RETURNS trigger AS $$
      BEGIN
        RAISE EXCEPTION 'booking_events is append-only; % is not permitted', TG_OP
          USING ERRCODE = 'restrict_violation';
      END;
      $$ LANGUAGE plpgsql;
    SQL

    create_trigger :booking_events_no_update,
                   on: :booking_events,
                   sql_definition: <<~SQL
      CREATE TRIGGER booking_events_no_update
        BEFORE UPDATE OR DELETE ON booking_events
        FOR EACH ROW EXECUTE FUNCTION booking_events_immutable();
    SQL
  end

  def down
    drop_trigger :booking_events_no_update, on: :booking_events
    drop_function :booking_events_immutable
  end
end
