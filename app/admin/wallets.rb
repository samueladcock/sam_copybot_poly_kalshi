ActiveAdmin.register Wallet do

  menu label: -> { inline_svg_tag('heroicons/wallet-outline.svg',class:"w-4 h-4 mr-1") + 'Wallet Watchlist' }
  # Specify parameters which should be permitted for assignment
  permit_params :label, :address, :note, :polymarket_username

 
  actions :all, except: []

  # Add or remove filters to toggle their visibility
  filter :id
  filter :label
  filter :address
  filter :created_at
  filter :updated_at

  # Add or remove columns to toggle their visibility in the index action
  index do
    selectable_column
    id_column
    column :polymarket_username
    column :address
    column :note
    actions
  end

  # Add or remove rows to toggle their visibility in the show action
  show do
    attributes_table_for(resource) do
      row :id
      row :label
      row :address
      row :created_at
      row :updated_at
    end
  end

  # Add or remove fields to toggle their visibility in the form
  form do |f|
    f.semantic_errors(*f.object.errors.attribute_names)
    f.inputs do
      f.input :polymarket_username, as: :string
      f.input :address, as: :string
      f.input :note, as: :text
    end
    f.actions
  end
end
