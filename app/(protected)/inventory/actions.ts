"use server";

import { revalidatePath } from "next/cache";
import { z } from "zod";
import { createSupabaseServerClient } from "@/lib/supabase/server";
import { hasMinimumRole, type AppRole } from "@/lib/auth/roles";

const addInventorySchema = z.object({
  isbn: z.string().min(10).max(17),
  acquisitionCost: z.coerce.number().nonnegative().optional(),
  shelfLocation: z.string().min(1).max(50),
  copyCount: z.coerce.number().int().positive().max(100),
});

type OpenLibraryBook = {
  title?: string;
  publish_date?: string;
  publishers?: string[];
  number_of_pages?: number;
};

async function fetchOpenLibraryBookByIsbn(isbn: string): Promise<OpenLibraryBook | null> {
  const key = `ISBN:${isbn}`;
  const response = await fetch(
    `https://openlibrary.org/api/books?bibkeys=${key}&format=json&jscmd=data`,
    { next: { revalidate: 60 * 60 } },
  );

  if (!response.ok) {
    return null;
  }

  const data = (await response.json()) as Record<string, OpenLibraryBook>;
  return data[key] ?? null;
}

export async function createBookInventoryItem(formData: FormData) {
  const parsed = addInventorySchema.safeParse({
    isbn: formData.get("isbn"),
    acquisitionCost: formData.get("acquisitionCost"),
    shelfLocation: formData.get("shelfLocation"),
    copyCount: formData.get("copyCount"),
  });

  if (!parsed.success) {
    return {
      ok: false,
      errors: parsed.error.flatten().fieldErrors,
      message: "Invalid form input.",
    } as const;
  }

  const supabase = await createSupabaseServerClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();

  if (!user) {
    throw new Error("Unauthorized");
  }

  const { data: profile } = await supabase
    .from("profiles")
    .select("role")
    .eq("id", user.id)
    .single();

  const userRole = profile?.role as AppRole | null;
  if (!hasMinimumRole(userRole, "librarian")) {
    throw new Error("Forbidden");
  }

  const openLibraryBook = await fetchOpenLibraryBookByIsbn(parsed.data.isbn);

  const title = openLibraryBook?.title ?? `Book (${parsed.data.isbn})`;

  const { data: upsertedBook, error: upsertBookError } = await supabase
    .from("books")
    .upsert(
      {
        isbn13: parsed.data.isbn,
        title,
        published_at: openLibraryBook?.publish_date ?? null,
        page_count: openLibraryBook?.number_of_pages ?? null,
      },
      { onConflict: "isbn13" },
    )
    .select("id")
    .single();

  if (upsertBookError || !upsertedBook) {
    return {
      ok: false,
      message: upsertBookError?.message ?? "Failed to create or update book.",
    } as const;
  }

  const inventoryPayload = Array.from({ length: parsed.data.copyCount }).map(() => ({
    book_id: upsertedBook.id,
    barcode: crypto.randomUUID(),
    shelf_location: parsed.data.shelfLocation,
    acquisition_cost: parsed.data.acquisitionCost ?? null,
    status: "available",
  }));

  const { error: inventoryError } = await supabase
    .from("inventory_items")
    .insert(inventoryPayload);

  if (inventoryError) {
    return { ok: false, message: inventoryError.message } as const;
  }

  revalidatePath("/inventory");

  return {
    ok: true,
    message: `${parsed.data.copyCount} copy/copies added for ${title}.`,
  } as const;
}
