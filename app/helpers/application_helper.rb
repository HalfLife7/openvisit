module ApplicationHelper
  # Integer cents → "$75.00". Money is stored as integer cents everywhere
  # (guide 3 decision); this is the one place cents become a display string.
  def format_cents(cents)
    number_to_currency(cents.to_d / 100)
  end
end
