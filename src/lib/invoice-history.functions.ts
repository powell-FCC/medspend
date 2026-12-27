import { createServerFn } from '@tanstack/react-start';
import type { SupabaseClient } from '@supabase/supabase-js';
import { z } from 'zod';
import { requireSupabaseAuth } from '@/integrations/supabase/auth-middleware';
import type { Database } from '@/integrations/supabase/types';
import type { DeleteInvoiceResult, InvoiceHistoryRow, PurchaseHistoryRow, RemovePostedDocumentResult, VendorHistoryRow } from '@/types/invoice-history';
import type { ProcessingStatus } from '@/types/invoice-processing';
import { getInvoiceDeletionEligibility, type InvoiceDocumentType } from '@/invoice/deletion';

const input = z.object({ organizationId: z.string().uuid() });
const deleteInput = z.object({ organizationId: z.string().uuid(), invoiceId: z.string().uuid() }).strict();
const removeInput = z.object({
  organizationId: z.string().uuid(), invoiceId: z.string().uuid(), expectedPostedAt: z.string().min(1),
  confirmation: z.string().max(200), reason: z.string().trim().min(10).max(1000),
}).strict();

// Same rule as remove_posted_financial_document: the document number, or REMOVE without one.
function removalConfirmationFor(invoice: { document_type: string | null; invoice_number: string | null; order_number: string | null } | undefined) {
  const clean = (value: string | null | undefined) => value?.trim() || null;
  if (!invoice) return 'REMOVE';
  const number = invoice.document_type === 'ORDER_CONFIRMATION' || invoice.document_type === 'PURCHASE_ORDER'
    ? clean(invoice.order_number) ?? clean(invoice.invoice_number)
    : clean(invoice.invoice_number) ?? clean(invoice.order_number);
  return number ?? 'REMOVE';
}

async function assertOwner(db: SupabaseClient<Database>, userId: string, organizationId: string) {
  const { data, error } = await db.from('organization_memberships').select('role')
    .eq('organization_id', organizationId).eq('user_id', userId).eq('active', true).maybeSingle();
  if (error) throw new Error(error.message);
  if (data?.role !== 'owner') throw new Error('Forbidden: owner access required');
}

async function loadHistory(db: SupabaseClient<Database>, organizationId: string) {
  const [sourcesResult, jobsResult, invoicesResult] = await Promise.all([
    db.from('vendor_invoices').select('id,original_filename,file_size,storage_path,status,created_at').eq('organization_id', organizationId).order('created_at', { ascending: false }),
    db.from('invoice_processing_jobs').select('invoice_id,status').eq('organization_id', organizationId),
    db.from('invoices').select('id,source_file_id,vendor_name,invoice_number,invoice_date,invoice_total,total_amount,processing_status,posted_at,document_type,order_number,order_date,created_at').eq('organization_id', organizationId),
  ]);
  if (sourcesResult.error) throw new Error(sourcesResult.error.message);
  if (jobsResult.error) throw new Error(jobsResult.error.message);
  if (invoicesResult.error) throw new Error(invoicesResult.error.message);
  const invoiceIds = (invoicesResult.data ?? []).map((row) => row.id);
  const itemsResult = invoiceIds.length
    ? await db.from('invoice_items').select('invoice_id').eq('organization_id', organizationId).in('invoice_id', invoiceIds)
    : { data: [], error: null };
  if (itemsResult.error) throw new Error(itemsResult.error.message);
  return { sources: sourcesResult.data ?? [], jobs: jobsResult.data ?? [], invoices: invoicesResult.data ?? [], items: itemsResult.data ?? [] };
}

export const listInvoiceHistoryFn = createServerFn({ method: 'POST' }).middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) => input.parse(value)).handler(async ({ data, context }) => {
    await assertOwner(context.supabase, context.userId, data.organizationId);
    const history = await loadHistory(context.supabase, data.organizationId);
    const rows: InvoiceHistoryRow[] = history.sources.map((source) => {
      const structured = history.invoices.find((invoice) => invoice.source_file_id === source.id);
      const job = history.jobs.find((candidate) => candidate.invoice_id === source.id);
      const status = (job?.status ?? source.status) as ProcessingStatus;
      const documentType = (structured?.document_type ?? 'UNKNOWN') as InvoiceDocumentType;
      return { vendorInvoiceId: source.id, filename: source.original_filename, vendor: structured?.vendor_name === 'Vendor pending extraction' ? null : structured?.vendor_name ?? null,
        uploadedAt: source.created_at, status,
        itemsProcessed: structured ? history.items.filter((item) => item.invoice_id === structured.id).length : 0,
        fileSize: source.file_size, storagePath: source.storage_path, documentType,
        documentNumber: documentType === 'ORDER_CONFIRMATION' || documentType === 'PURCHASE_ORDER' ? structured?.order_number ?? null : structured?.invoice_number ?? null,
        documentDate: documentType === 'ORDER_CONFIRMATION' || documentType === 'PURCHASE_ORDER' ? structured?.order_date ?? null : structured?.invoice_date ?? null,
        total: structured?.invoice_total ?? structured?.total_amount ?? null,
        posted: Boolean(structured?.posted_at || structured?.processing_status === 'completed' || status === 'completed'),
        postedAt: structured?.posted_at ?? null, removalConfirmation: removalConfirmationFor(structured),
        deletionEligibility: getInvoiceDeletionEligibility({ status, processingStatus: structured?.processing_status ?? null, postedAt: structured?.posted_at ?? null }) };
    });
    return rows;
  });

export const deleteInvoiceFn = createServerFn({ method: 'POST' }).middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) => deleteInput.parse(value)).handler(async ({ data, context }) => {
    await assertOwner(context.supabase, context.userId, data.organizationId);
    const { data: deleted, error } = await context.supabase.rpc('delete_invoice_permanently', {
      _organization_id: data.organizationId, _source_file_id: data.invoiceId,
    });
    if (error) {
      if (/currently being processed/i.test(error.message)) throw new Error('This document is currently being processed. Try again when processing is complete.');
      if (/inventory.*negative|history.*(?:begin|become).*negative|provenance is incomplete/i.test(error.message)) throw new Error(error.message);
      if (/owner access required/i.test(error.message)) throw new Error('Only organization owners can permanently delete documents.');
      if (/must be removed with a recorded reason/i.test(error.message)) throw new Error('This document is posted. Remove it with a recorded reason instead.');
      throw new Error('Invoice deletion could not be completed. No changes were made.');
    }
    const result = deleted as { storagePath?: unknown } | null;
    if (!result || typeof result.storagePath !== 'string') throw new Error('Invoice deletion did not return a trusted source file.');

    const storage = await context.supabase.storage.from('vendor-invoices').remove([result.storagePath]);
    const storageDeleted = !storage.error;
    return {
      deleted: true,
      storageDeleted,
      warning: storageDeleted ? null : 'Document deleted, but its uploaded file could not be removed.',
    } satisfies DeleteInvoiceResult;
  });

// Phase 7G.1: received stock that was put away blocks the removal. Moving it back only on paper
// would make the locations wrong.
const RECEIVED_STOCK_PUT_AWAY = 'Only move stock back if it is really there. Do not record a move just to remove this document; contact support to correct it.';

// Phase 7E: a posted document leaves only through the audited removal. Its source PDF is kept
// (the storage delete policy refuses it), so this never calls storage.remove.
export const removePostedDocumentFn = createServerFn({ method: 'POST' }).middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) => removeInput.parse(value)).handler(async ({ data, context }) => {
    await assertOwner(context.supabase, context.userId, data.organizationId);
    const { data: removed, error } = await context.supabase.rpc('remove_posted_financial_document', {
      _organization_id: data.organizationId, _source_file_id: data.invoiceId, _expected_posted_at: data.expectedPostedAt,
      _confirmation: data.confirmation, _reason: data.reason,
    });
    if (error) {
      if (/back to Unassigned/i.test(error.message)) throw new Error(`${error.message} ${RECEIVED_STOCK_PUT_AWAY}`);
      if (error.code === '22023' || error.code === '55000') throw new Error(error.message);
      if (/inventory.*negative|history.*(?:begin|become).*negative|provenance is incomplete|physically counted/i.test(error.message)) throw new Error(error.message);
      if (error.code === '42501' || /owner access required/i.test(error.message)) throw new Error('Only organization owners can remove posted documents.');
      throw new Error('The posted document could not be removed. No changes were made.');
    }
    const result = removed as { removalId?: unknown } | null;
    if (!result || typeof result.removalId !== 'string') throw new Error('The removal did not return its record.');
    return { removed: true, removalId: result.removalId, sourceFileRetained: true } satisfies RemovePostedDocumentResult;
  });

export const listPurchaseHistoryFn = createServerFn({ method: 'POST' }).middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) => input.parse(value)).handler(async ({ data, context }) => {
    await assertOwner(context.supabase, context.userId, data.organizationId);
    const history = await loadHistory(context.supabase, data.organizationId);
    const rows: PurchaseHistoryRow[] = history.invoices.filter((invoice) => invoice.processing_status === 'completed' && invoice.vendor_name && invoice.vendor_name !== 'Vendor pending extraction').map((invoice) => ({
      invoiceId: invoice.id, date: invoice.invoice_date ?? invoice.created_at, vendor: invoice.vendor_name!, invoiceNumber: invoice.invoice_number,
      itemCount: history.items.filter((item) => item.invoice_id === invoice.id).length, total: invoice.invoice_total,
    })).sort((a, b) => (b.date ?? '').localeCompare(a.date ?? ''));
    return rows;
  });

export const listVendorHistoryFn = createServerFn({ method: 'POST' }).middleware([requireSupabaseAuth])
  .inputValidator((value: unknown) => input.parse(value)).handler(async ({ data, context }) => {
    await assertOwner(context.supabase, context.userId, data.organizationId);
    const { data: invoices, error } = await context.supabase.from('invoices')
      .select('vendor_name,invoice_date,created_at').eq('organization_id', data.organizationId).not('vendor_name', 'is', null);
    if (error) throw new Error(error.message);
    const vendors = new Map<string, VendorHistoryRow>();
    for (const invoice of invoices ?? []) {
      const name = invoice.vendor_name?.trim(); if (!name || name === 'Vendor pending extraction') continue;
      const date = invoice.invoice_date ?? invoice.created_at; const current = vendors.get(name.toLowerCase());
      if (current) { current.invoiceCount += 1; if (!current.lastPurchaseDate || date > current.lastPurchaseDate) current.lastPurchaseDate = date; }
      else vendors.set(name.toLowerCase(), { vendorName: name, invoiceCount: 1, lastPurchaseDate: date });
    }
    return [...vendors.values()].sort((a, b) => a.vendorName.localeCompare(b.vendorName));
  });
