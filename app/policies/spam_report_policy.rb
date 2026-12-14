class SpamReportPolicy < ApplicationPolicy
  def create?
    user.sub_permission?(resource: SpamReport, clause: :submit)
  end
end
