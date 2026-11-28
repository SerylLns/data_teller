module DataTeller
  # `format:` and `cents:` on a metric or a dimension (ADR 0017 D4).
  module Formats
    LIST = %i[money].freeze

    module_function

    def format(value, kind, never_money: false)
      return nil if value.nil?

      unless (value.is_a?(Symbol) || value.is_a?(String)) && LIST.include?(value.to_sym)
        raise DeclarationError, "#{kind}: format must be one of #{LIST.inspect}, got #{value.inspect}"
      end
      raise DeclarationError, "#{kind}: a count is never money, format: :money does not apply" if never_money

      value.to_sym
    end

    # nil: from the column's name (_cents). true or false: said by the developer.
    def cents(value, kind)
      return value if value.nil? || value == true || value == false

      raise DeclarationError, "#{kind}: cents must be true or false, got #{value.inspect}"
    end
  end
end
