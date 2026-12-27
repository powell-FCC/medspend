import type { SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@/integrations/supabase/types";

// Who may do what in inventory. Each server function checks here first and its database
// function checks again.
//   owner:  quantity adjustments, item create and edit, categories, count schedule.
//   admin:  (owner or admin) general stock moves, count review, label revoke and replace,
//           item requests.
//   member: (Staff, admin or owner) locations, assignments, put-away, labels, Min/Target,
//           counts (Phase 7G.1).
type Db = SupabaseClient<Database>;

async function activeRole(db: Db, userId: string, organizationId: string) {
  const { data, error } = await db
    .from("organization_memberships")
    .select("role")
    .eq("organization_id", organizationId)
    .eq("user_id", userId)
    .eq("active", true)
    .maybeSingle();
  if (error) throw new Error(error.message);
  return data?.role;
}

export async function assertInventoryOwner(db: Db, userId: string, organizationId: string) {
  if ((await activeRole(db, userId, organizationId)) !== "owner")
    throw new Error("Forbidden: owner access required");
}

export async function assertInventoryAdmin(db: Db, userId: string, organizationId: string) {
  const role = await activeRole(db, userId, organizationId);
  if (role !== "owner" && role !== "admin")
    throw new Error("Forbidden: owner or admin access required");
}

export async function assertInventoryMember(db: Db, userId: string, organizationId: string) {
  if (!(await activeRole(db, userId, organizationId)))
    throw new Error("Forbidden: organization membership required");
}
