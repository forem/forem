module Credits
  class Ledger
    Item = Struct.new(:purchase, :cost, :purchased_at, keyword_init: true)

    def self.call(...)
      new(...).call
    end

    def initialize(user)
      @user = user
    end

    def call
      # build the ledger for the user
      ledger = {
        [User.name, user.id] => build_ledger_for(user.credits)
      }

      # build the ledger for the organizations the user is an admin at
      user.admin_organizations.find_each do |org|
        ledger[[Organization.name, org.id]] = build_ledger_for(org.credits)
      end

      ledger
    end

    private

    attr_reader :user

    def purchaseable
      %w[Listing]
    end

    def load_credits_purchases(credits)
      credits.spent.select(
        :purchase_id,
        :purchase_type,
        Arel.sql("COUNT(*)").as("cost"),
        Arel.sql("MAX(spent_at)").as("purchased_at"),
      ).group(:purchase_id, :purchase_type).order(purchased_at: :desc)
    end

    def build_ledger_for(credits)
      credits_purchases = load_credits_purchases(credits)
      credits_purchases_with_purchase = credits_purchases.select(&:purchase_type)
      credits_purchases_without_purchase = credits_purchases.reject(&:purchase_type)
      items = []

      if credits_purchases_with_purchase.present?
        # to avoid N+1 on purchases, we load them by type separately
        credits_purchases_with_purchase.group_by(&:purchase_type).each do |purchase_type, credits_purchases_by_type|
          purchase_klass = purchase_type.constantize
          next unless purchase_klass

          purchases_by_id = purchase_klass.where(id: credits_purchases_by_type.map(&:purchase_id)).index_by(&:id)
          credits_purchases_by_type.each do |credit_purchase|
            items << Item.new(
              purchase: purchases_by_id[credit_purchase.purchase_id],
              cost: credit_purchase.cost.to_i,
              purchased_at: credit_purchase.purchased_at,
            )
          end
        end
      end

      # add items without a purchase association lumped at the bottom
      if credits_purchases_without_purchase.present?
        total_cost = credits_purchases_without_purchase.sum(&:cost)
        items << Item.new(cost: total_cost.to_i)
      end

      items
    end
  end
end
