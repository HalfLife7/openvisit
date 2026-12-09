# The first-run checklist (Phase 2 Step 1): what a clinic made by
# tenants:bootstrap still needs before its calendar and booking form work.
# Reads tenant data, so it runs under the current tenant (both layers), like
# every other staff read.
class ClinicSetup
  Item = Data.define(:key, :label, :done)

  def items
    @items ||= [
      Item.new(key: :location, label: "Location", done: Location.exists?),
      # The same predicate book! enforces — the calendar roster and booking
      # form read it too, so "done" here means someone can actually be booked.
      Item.new(key: :practitioner, label: "At least one bookable practitioner", done: User.bookable.exists?),
      Item.new(key: :service, label: "At least one service", done: Service.active.exists?)
    ]
  end

  def complete? = items.all?(&:done)
end
