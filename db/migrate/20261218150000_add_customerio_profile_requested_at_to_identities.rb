class AddCustomerioProfileRequestedAtToIdentities < ActiveRecord::Migration[8.0]
  def change
    add_column :identities, :customerio_profile_requested_at, :datetime
  end
end
