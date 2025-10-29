ActiveAdmin.register ApiRequestLog do

  menu label: -> { inline_svg_tag('heroicons/document-text-outline.svg',class:"w-4 h-4 mr-1") + 'API Request Logs' }
  # Specify parameters which should be permitted for assignment
  permit_params :kind, :url, :content

  # For security, limit the actions that should be available
  actions :all, except: []

  # Add or remove filters to toggle their visibility
  filter :id
  filter :kind
  filter :url
  filter :content
  filter :created_at
  filter :updated_at

  # Add or remove columns to toggle their visibility in the index action
  index do
    selectable_column
    id_column
    column :kind
    column :url
    column :content
    column :created_at
    column :updated_at
    actions
  end

  # Add or remove rows to toggle their visibility in the show action
  show do
    attributes_table_for(resource) do
      row :id
      row :kind
      row :url
      row :content
      row :created_at
      row :updated_at
    end
  end

  # Add or remove fields to toggle their visibility in the form
  form do |f|
    f.semantic_errors(*f.object.errors.attribute_names)
    f.inputs do
      f.input :kind
      f.input :url
      f.input :content
    end
    f.actions
  end
end
