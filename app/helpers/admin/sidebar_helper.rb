module Admin
  module SidebarHelper
    def sidebar_item_active?(item, active_controller = corresponding_controller_name)
      active_controller == item.controller.to_s
    end

    def corresponding_controller_name
      corresponding_menu_item&.controller&.to_s || deduced_controller(request)
    end

    private

    def corresponding_menu_item
      scope = deduced_scope(request)
      controller = deduced_controller(request)
      return if scope.blank? || controller.blank?

      AdminMenu.nested_menu_items(scope, controller)
    end
  end
end
