# Form-boundary dollar accessors over an integer cents column. Cents stay
# the single source of truth (guide 3 decision: money = integer cents CAD);
# forms read and write dollars so nobody types 7500 meaning $75.
#
# Parsing is BigDecimal, never Float — (19.99 * 100).to_i == 1998 — rounded
# half-up to whole cents. Blank and unparseable input both become nil: nil
# fails the presence validation where cents are required (Service) and means
# "inherit the default" where they're optional (PractitionerService).
module DollarField
  extend ActiveSupport::Concern

  class_methods do
    # dollar_field :price_cents defines #price_dollars and #price_dollars=.
    def dollar_field(cents_attribute)
      prefix = cents_attribute.to_s.delete_suffix("_cents")

      define_method(:"#{prefix}_dollars") do
        cents = public_send(cents_attribute)
        cents && cents.to_d / 100
      end

      define_method(:"#{prefix}_dollars=") do |value|
        dollars = BigDecimal(value.to_s.strip, exception: false)
        public_send(:"#{cents_attribute}=", dollars && (dollars * 100).round)
      end
    end
  end
end
