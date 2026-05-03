export const APP_ROLES = ["super_admin", "librarian", "member"] as const;

export type AppRole = (typeof APP_ROLES)[number];

const ROLE_ORDER: Record<AppRole, number> = {
  member: 1,
  librarian: 2,
  super_admin: 3,
};

export function hasMinimumRole(
  userRole: AppRole | null | undefined,
  minimumRole: AppRole,
) {
  if (!userRole) return false;
  return ROLE_ORDER[userRole] >= ROLE_ORDER[minimumRole];
}
