import { redirect } from "next/navigation";
import { createSupabaseServerClient } from "@/lib/supabase/server";
import { hasMinimumRole, type AppRole } from "@/lib/auth/roles";

type ProtectedLayoutProps = Readonly<{
  children: React.ReactNode;
}>;

export default async function ProtectedLayout({ children }: ProtectedLayoutProps) {
  const supabase = await createSupabaseServerClient();

  const {
    data: { user },
  } = await supabase.auth.getUser();

  if (!user) {
    redirect("/login");
  }

  const { data: profile, error } = await supabase
    .from("profiles")
    .select("role, full_name")
    .eq("id", user.id)
    .single();

  if (error || !profile) {
    redirect("/forbidden");
  }

  const role = profile.role as AppRole | null;
  if (!hasMinimumRole(role, "member")) {
    redirect("/forbidden");
  }

  return (
    <div className="min-h-screen bg-slate-50">
      <header className="border-b bg-white px-6 py-4">
        <div className="mx-auto flex w-full max-w-7xl items-center justify-between">
          <div>
            <p className="text-sm text-slate-500">Library Management System</p>
            <h1 className="text-lg font-semibold text-slate-900">
              Welcome, {profile.full_name ?? "User"}
            </h1>
          </div>
          <span className="rounded-full bg-slate-100 px-3 py-1 text-xs font-medium uppercase text-slate-700">
            {role ?? "member"}
          </span>
        </div>
      </header>

      <main className="mx-auto w-full max-w-7xl p-6">{children}</main>
    </div>
  );
}
