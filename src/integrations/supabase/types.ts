export type Json =
  | string
  | number
  | boolean
  | null
  | { [key: string]: Json | undefined }
  | Json[]

export type Database = {
  // Allows to automatically instantiate createClient with right options
  // instead of createClient<Database, { PostgrestVersion: 'XX' }>(URL, KEY)
  __InternalSupabase: {
    PostgrestVersion: "14.5"
  }
  public: {
    Tables: {
      inventory_count_lines: {
        Row: {
          count_session_id: string
          counted_quantity: number
          created_at: string
          delta: number
          id: string
          inventory_item_id: string
          inventory_location_id: string
          item_name: string
          item_sku: string | null
          item_unit: string
          observed_version: number
          organization_id: string
          previous_quantity: number
        }
        Insert: {
          count_session_id: string
          counted_quantity: number
          created_at: string
          delta: number
          id?: string
          inventory_item_id: string
          inventory_location_id: string
          item_name: string
          item_sku?: string | null
          item_unit: string
          observed_version: number
          organization_id: string
          previous_quantity: number
        }
        Update: {
          count_session_id?: string
          counted_quantity?: number
          created_at?: string
          delta?: number
          id?: string
          inventory_item_id?: string
          inventory_location_id?: string
          item_name?: string
          item_sku?: string | null
          item_unit?: string
          observed_version?: number
          organization_id?: string
          previous_quantity?: number
        }
        Relationships: [
          {
            foreignKeyName: "inventory_count_lines_count_session_id_organization_id_inv_fkey"
            columns: [
              "count_session_id",
              "organization_id",
              "inventory_location_id",
            ]
            isOneToOne: false
            referencedRelation: "inventory_count_sessions"
            referencedColumns: [
              "id",
              "organization_id",
              "inventory_location_id",
            ]
          },
          {
            foreignKeyName: "inventory_count_lines_inventory_item_id_organization_id_fkey"
            columns: ["inventory_item_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "inventory_items"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "inventory_count_lines_inventory_location_id_organization_i_fkey"
            columns: ["inventory_location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "inventory_locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "inventory_count_lines_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      inventory_count_sessions: {
        Row: {
          changed_count: number
          counted_by: string
          created_at: string
          id: string
          idempotency_key: string
          inventory_location_id: string
          line_count: number
          organization_id: string
          request_hash: string
          submitted_at: string
        }
        Insert: {
          changed_count: number
          counted_by: string
          created_at?: string
          id?: string
          idempotency_key: string
          inventory_location_id: string
          line_count: number
          organization_id: string
          request_hash: string
          submitted_at: string
        }
        Update: {
          changed_count?: number
          counted_by?: string
          created_at?: string
          id?: string
          idempotency_key?: string
          inventory_location_id?: string
          line_count?: number
          organization_id?: string
          request_hash?: string
          submitted_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "inventory_count_sessions_inventory_location_id_organizatio_fkey"
            columns: ["inventory_location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "inventory_locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "inventory_count_sessions_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      inventory_location_labels: {
        Row: {
          created_at: string
          created_by: string
          id: string
          inventory_location_id: string
          organization_id: string
          revoked_at: string | null
          revoked_by: string | null
          token_hash: string
        }
        Insert: {
          created_at?: string
          created_by: string
          id?: string
          inventory_location_id: string
          organization_id: string
          revoked_at?: string | null
          revoked_by?: string | null
          token_hash: string
        }
        Update: {
          created_at?: string
          created_by?: string
          id?: string
          inventory_location_id?: string
          organization_id?: string
          revoked_at?: string | null
          revoked_by?: string | null
          token_hash?: string
        }
        Relationships: [
          {
            foreignKeyName: "inventory_location_labels_inventory_location_id_organizati_fkey"
            columns: ["inventory_location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "inventory_locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "inventory_location_labels_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      organization_budgets: {
        Row: { id: string; organization_id: string; name: string; period_start: string; period_end: string; amount: number; active: boolean; created_at: string; updated_at: string }
        Insert: { id?: string; organization_id: string; name: string; period_start: string; period_end: string; amount: number; active?: boolean; created_at?: string; updated_at?: string }
        Update: { id?: string; organization_id?: string; name?: string; period_start?: string; period_end?: string; amount?: number; active?: boolean; created_at?: string; updated_at?: string }
        Relationships: [{ foreignKeyName: "organization_budgets_organization_id_fkey"; columns: ["organization_id"]; isOneToOne: false; referencedRelation: "organizations"; referencedColumns: ["id"] }]
      }
      supply_request_commitments: {
        Row: { id: string; organization_id: string; supply_request_id: string; amount: number; currency_code: string; total_item_count: number; priced_item_count: number; pricing_status: string; status: string; committed_at: string; committed_by: string | null; released_at: string | null; released_by: string | null; release_kind: string | null; release_reason: string | null; created_at: string }
        Insert: { id?: string; organization_id: string; supply_request_id: string; amount: number; currency_code?: string; total_item_count: number; priced_item_count: number; pricing_status: string; status?: string; committed_at?: string; committed_by?: string | null; released_at?: string | null; released_by?: string | null; release_kind?: string | null; release_reason?: string | null; created_at?: string }
        Update: { id?: string; organization_id?: string; supply_request_id?: string; amount?: number; currency_code?: string; total_item_count?: number; priced_item_count?: number; pricing_status?: string; status?: string; committed_at?: string; committed_by?: string | null; released_at?: string | null; released_by?: string | null; release_kind?: string | null; release_reason?: string | null; created_at?: string }
        Relationships: []
      }
      supply_request_commitment_items: {
        Row: { id: string; organization_id: string; commitment_id: string; supply_request_item_id: string; quantity_snapshot: number; unit_cost_snapshot: number | null; line_amount_snapshot: number | null; currency_code: string | null; price_source: string; price_reference_id: string | null; created_at: string }
        Insert: { id?: string; organization_id: string; commitment_id: string; supply_request_item_id: string; quantity_snapshot: number; unit_cost_snapshot?: number | null; line_amount_snapshot?: number | null; currency_code?: string | null; price_source: string; price_reference_id?: string | null; created_at?: string }
        Update: { id?: string; organization_id?: string; commitment_id?: string; supply_request_item_id?: string; quantity_snapshot?: number; unit_cost_snapshot?: number | null; line_amount_snapshot?: number | null; currency_code?: string | null; price_source?: string; price_reference_id?: string | null; created_at?: string }
        Relationships: []
      }

      catalog_categories: {
        Row: {
          active: boolean
          created_at: string
          id: string
          name: string
          normalized_name: string
          parent_category_id: string | null
          updated_at: string
        }
        Insert: {
          active?: boolean
          created_at?: string
          id?: string
          name: string
          normalized_name: string
          parent_category_id?: string | null
          updated_at?: string
        }
        Update: {
          active?: boolean
          created_at?: string
          id?: string
          name?: string
          normalized_name?: string
          parent_category_id?: string | null
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "catalog_categories_parent_category_id_fkey"
            columns: ["parent_category_id"]
            isOneToOne: false
            referencedRelation: "catalog_categories"
            referencedColumns: ["id"]
          },
        ]
      }
      catalog_import_batches: {
        Row: {
          artifact_name: string | null
          artifact_sha256: string | null
          catalog_vendor_id: string
          completed_at: string | null
          created_at: string
          error_count: number
          id: string
          matched_record_count: number
          metadata: Json
          raw_record_count: number
          source_name: string
          source_uri: string | null
          source_version: string
          started_at: string | null
          status: string
          unique_key_count: number
          unmatched_record_count: number
          updated_at: string
          warning_count: number
        }
        Insert: {
          artifact_name?: string | null
          artifact_sha256?: string | null
          catalog_vendor_id: string
          completed_at?: string | null
          created_at?: string
          error_count?: number
          id?: string
          matched_record_count?: number
          metadata?: Json
          raw_record_count?: number
          source_name: string
          source_uri?: string | null
          source_version: string
          started_at?: string | null
          status?: string
          unique_key_count?: number
          unmatched_record_count?: number
          updated_at?: string
          warning_count?: number
        }
        Update: {
          artifact_name?: string | null
          artifact_sha256?: string | null
          catalog_vendor_id?: string
          completed_at?: string | null
          created_at?: string
          error_count?: number
          id?: string
          matched_record_count?: number
          metadata?: Json
          raw_record_count?: number
          source_name?: string
          source_uri?: string | null
          source_version?: string
          started_at?: string | null
          status?: string
          unique_key_count?: number
          unmatched_record_count?: number
          updated_at?: string
          warning_count?: number
        }
        Relationships: [
          {
            foreignKeyName: "catalog_import_batches_catalog_vendor_id_fkey"
            columns: ["catalog_vendor_id"]
            isOneToOne: false
            referencedRelation: "catalog_vendors"
            referencedColumns: ["id"]
          },
        ]
      }
      catalog_products: {
        Row: {
          active: boolean
          catalog_category_id: string | null
          created_at: string
          description: string | null
          id: string
          manufacturer: string | null
          name: string
          normalized_manufacturer: string | null
          normalized_name: string
          updated_at: string
          verification_status: string
        }
        Insert: {
          active?: boolean
          catalog_category_id?: string | null
          created_at?: string
          description?: string | null
          id?: string
          manufacturer?: string | null
          name: string
          normalized_manufacturer?: string | null
          normalized_name: string
          updated_at?: string
          verification_status?: string
        }
        Update: {
          active?: boolean
          catalog_category_id?: string | null
          created_at?: string
          description?: string | null
          id?: string
          manufacturer?: string | null
          name?: string
          normalized_manufacturer?: string | null
          normalized_name?: string
          updated_at?: string
          verification_status?: string
        }
        Relationships: [
          {
            foreignKeyName: "catalog_products_catalog_category_id_fkey"
            columns: ["catalog_category_id"]
            isOneToOne: false
            referencedRelation: "catalog_categories"
            referencedColumns: ["id"]
          },
        ]
      }
      catalog_source_records: {
        Row: {
          catalog_vendor_id: string
          created_at: string
          id: string
          import_batch_id: string
          matched_catalog_vendor_product_id: string | null
          normalized_raw_vendor_sku: string | null
          raw_category: string | null
          raw_data: Json
          raw_package: string | null
          raw_product_name: string | null
          raw_subsection: string | null
          raw_variant: string | null
          raw_vendor_sku: string | null
          raw_vendor_sku_match_key: string | null
          resolution_status: string
          resolved_at: string | null
          source_ordinal: number
          source_page: string | null
          updated_at: string
        }
        Insert: {
          catalog_vendor_id: string
          created_at?: string
          id?: string
          import_batch_id: string
          matched_catalog_vendor_product_id?: string | null
          normalized_raw_vendor_sku?: string | null
          raw_category?: string | null
          raw_data: Json
          raw_package?: string | null
          raw_product_name?: string | null
          raw_subsection?: string | null
          raw_variant?: string | null
          raw_vendor_sku?: string | null
          raw_vendor_sku_match_key?: string | null
          resolution_status?: string
          resolved_at?: string | null
          source_ordinal: number
          source_page?: string | null
          updated_at?: string
        }
        Update: {
          catalog_vendor_id?: string
          created_at?: string
          id?: string
          import_batch_id?: string
          matched_catalog_vendor_product_id?: string | null
          normalized_raw_vendor_sku?: string | null
          raw_category?: string | null
          raw_data?: Json
          raw_package?: string | null
          raw_product_name?: string | null
          raw_subsection?: string | null
          raw_variant?: string | null
          raw_vendor_sku?: string | null
          raw_vendor_sku_match_key?: string | null
          resolution_status?: string
          resolved_at?: string | null
          source_ordinal?: number
          source_page?: string | null
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "catalog_source_records_batch_vendor_fk"
            columns: ["import_batch_id", "catalog_vendor_id"]
            isOneToOne: false
            referencedRelation: "catalog_import_batches"
            referencedColumns: ["id", "catalog_vendor_id"]
          },
          {
            foreignKeyName: "catalog_source_records_match_vendor_fk"
            columns: ["matched_catalog_vendor_product_id", "catalog_vendor_id"]
            isOneToOne: false
            referencedRelation: "catalog_vendor_products"
            referencedColumns: ["id", "catalog_vendor_id"]
          },
        ]
      }
      catalog_vendor_products: {
        Row: {
          active: boolean
          catalog_product_id: string
          catalog_vendor_id: string
          created_at: string
          currency_code: string | null
          discontinued: boolean
          id: string
          manufacturer_sku: string | null
          normalized_manufacturer_sku: string | null
          normalized_vendor_sku: string
          package_description: string | null
          package_quantity: number | null
          package_status: string
          package_unit: string | null
          source_catalog_price: number | null
          updated_at: string
          vendor_sku: string
          vendor_sku_match_key: string | null
          verification_status: string
        }
        Insert: {
          active?: boolean
          catalog_product_id: string
          catalog_vendor_id: string
          created_at?: string
          currency_code?: string | null
          discontinued?: boolean
          id?: string
          manufacturer_sku?: string | null
          normalized_manufacturer_sku?: string | null
          normalized_vendor_sku: string
          package_description?: string | null
          package_quantity?: number | null
          package_status?: string
          package_unit?: string | null
          source_catalog_price?: number | null
          updated_at?: string
          vendor_sku: string
          vendor_sku_match_key?: string | null
          verification_status?: string
        }
        Update: {
          active?: boolean
          catalog_product_id?: string
          catalog_vendor_id?: string
          created_at?: string
          currency_code?: string | null
          discontinued?: boolean
          id?: string
          manufacturer_sku?: string | null
          normalized_manufacturer_sku?: string | null
          normalized_vendor_sku?: string
          package_description?: string | null
          package_quantity?: number | null
          package_status?: string
          package_unit?: string | null
          source_catalog_price?: number | null
          updated_at?: string
          vendor_sku?: string
          vendor_sku_match_key?: string | null
          verification_status?: string
        }
        Relationships: [
          {
            foreignKeyName: "catalog_vendor_products_catalog_product_id_fkey"
            columns: ["catalog_product_id"]
            isOneToOne: false
            referencedRelation: "catalog_products"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "catalog_vendor_products_catalog_vendor_id_fkey"
            columns: ["catalog_vendor_id"]
            isOneToOne: false
            referencedRelation: "catalog_vendors"
            referencedColumns: ["id"]
          },
        ]
      }
      catalog_vendors: {
        Row: {
          active: boolean
          created_at: string
          domain: string | null
          id: string
          name: string
          normalized_name: string
          updated_at: string
          website: string | null
        }
        Insert: {
          active?: boolean
          created_at?: string
          domain?: string | null
          id?: string
          name: string
          normalized_name: string
          updated_at?: string
          website?: string | null
        }
        Update: {
          active?: boolean
          created_at?: string
          domain?: string | null
          id?: string
          name?: string
          normalized_name?: string
          updated_at?: string
          website?: string | null
        }
        Relationships: []
      }
      catalog_verification_overrides: {
        Row: {
          active: boolean
          catalog_vendor_id: string
          catalog_vendor_product_id: string | null
          created_at: string
          created_by: string | null
          effective_from: string
          effective_to: string | null
          evidence: Json
          evidence_status: string
          id: string
          import_batch_id: string | null
          normalized_source_vendor_sku: string | null
          normalized_verified_vendor_sku: string | null
          notes: string | null
          override_type: string
          production_rule: string
          source_record_id: string | null
          source_vendor_sku: string | null
          updated_at: string
          verified_vendor_sku: string | null
        }
        Insert: {
          active?: boolean
          catalog_vendor_id: string
          catalog_vendor_product_id?: string | null
          created_at?: string
          created_by?: string | null
          effective_from?: string
          effective_to?: string | null
          evidence?: Json
          evidence_status?: string
          id?: string
          import_batch_id?: string | null
          normalized_source_vendor_sku?: string | null
          normalized_verified_vendor_sku?: string | null
          notes?: string | null
          override_type: string
          production_rule: string
          source_record_id?: string | null
          source_vendor_sku?: string | null
          updated_at?: string
          verified_vendor_sku?: string | null
        }
        Update: {
          active?: boolean
          catalog_vendor_id?: string
          catalog_vendor_product_id?: string | null
          created_at?: string
          created_by?: string | null
          effective_from?: string
          effective_to?: string | null
          evidence?: Json
          evidence_status?: string
          id?: string
          import_batch_id?: string | null
          normalized_source_vendor_sku?: string | null
          normalized_verified_vendor_sku?: string | null
          notes?: string | null
          override_type?: string
          production_rule?: string
          source_record_id?: string | null
          source_vendor_sku?: string | null
          updated_at?: string
          verified_vendor_sku?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "catalog_verification_overrides_batch_vendor_fk"
            columns: ["import_batch_id", "catalog_vendor_id"]
            isOneToOne: false
            referencedRelation: "catalog_import_batches"
            referencedColumns: ["id", "catalog_vendor_id"]
          },
          {
            foreignKeyName: "catalog_verification_overrides_catalog_vendor_id_fkey"
            columns: ["catalog_vendor_id"]
            isOneToOne: false
            referencedRelation: "catalog_vendors"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "catalog_verification_overrides_product_vendor_fk"
            columns: ["catalog_vendor_product_id", "catalog_vendor_id"]
            isOneToOne: false
            referencedRelation: "catalog_vendor_products"
            referencedColumns: ["id", "catalog_vendor_id"]
          },
          {
            foreignKeyName: "catalog_verification_overrides_source_vendor_fk"
            columns: ["source_record_id", "catalog_vendor_id"]
            isOneToOne: false
            referencedRelation: "catalog_source_records"
            referencedColumns: ["id", "catalog_vendor_id"]
          },
        ]
      }
      inventory_adjustments: {
        Row: {
          adjustment_amount: number
          created_at: string
          created_by: string
          id: string
          idempotency_key: string | null
          inventory_count_line_id: string | null
          inventory_item_id: string
          inventory_location_id: string | null
          new_quantity: number
          organization_id: string
          previous_quantity: number
          reason: string
          source_invoice_id: string | null
          source_invoice_item_id: string | null
          source_type: string | null
        }
        Insert: {
          adjustment_amount: number
          created_at?: string
          created_by: string
          id?: string
          idempotency_key?: string | null
          inventory_count_line_id?: string | null
          inventory_item_id: string
          inventory_location_id?: string | null
          new_quantity: number
          organization_id: string
          previous_quantity: number
          reason: string
          source_invoice_id?: string | null
          source_invoice_item_id?: string | null
          source_type?: string | null
        }
        Update: {
          adjustment_amount?: number
          created_at?: string
          created_by?: string
          id?: string
          idempotency_key?: string | null
          inventory_count_line_id?: string | null
          inventory_item_id?: string
          inventory_location_id?: string | null
          new_quantity?: number
          organization_id?: string
          previous_quantity?: number
          reason?: string
          source_invoice_id?: string | null
          source_invoice_item_id?: string | null
          source_type?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "inventory_adjustments_count_line_fk"
            columns: [
              "inventory_count_line_id",
              "inventory_item_id",
              "inventory_location_id",
            ]
            isOneToOne: false
            referencedRelation: "inventory_count_lines"
            referencedColumns: [
              "id",
              "inventory_item_id",
              "inventory_location_id",
            ]
          },
          {
            foreignKeyName: "inventory_adjustments_inventory_item_id_fkey"
            columns: ["inventory_item_id"]
            isOneToOne: false
            referencedRelation: "inventory_items"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "inventory_adjustments_location_org_fk"
            columns: ["inventory_location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "inventory_locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "inventory_adjustments_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "inventory_adjustments_source_invoice_org_fk"
            columns: ["source_invoice_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "invoices"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "inventory_adjustments_source_item_org_fk"
            columns: ["source_invoice_item_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "invoice_items"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      inventory_categories: {
        Row: {
          created_at: string
          id: string
          name: string
          organization_id: string
        }
        Insert: {
          created_at?: string
          id?: string
          name: string
          organization_id: string
        }
        Update: {
          created_at?: string
          id?: string
          name?: string
          organization_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "inventory_categories_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      inventory_items: {
        Row: {
          active: boolean
          category: string | null
          created_at: string
          description: string | null
          id: string
          last_purchase_date: string | null
          last_purchase_price: number | null
          manufacturer: string | null
          name: string
          organization_id: string
          par_level: number | null
          product_id: string | null
          quantity: number
          sku: string | null
          unit: string
          updated_at: string
          vendor_name: string | null
        }
        Insert: {
          active?: boolean
          category?: string | null
          created_at?: string
          description?: string | null
          id?: string
          last_purchase_date?: string | null
          last_purchase_price?: number | null
          manufacturer?: string | null
          name: string
          organization_id: string
          par_level?: number | null
          product_id?: string | null
          quantity?: number
          sku?: string | null
          unit: string
          updated_at?: string
          vendor_name?: string | null
        }
        Update: {
          active?: boolean
          category?: string | null
          created_at?: string
          description?: string | null
          id?: string
          last_purchase_date?: string | null
          last_purchase_price?: number | null
          manufacturer?: string | null
          name?: string
          organization_id?: string
          par_level?: number | null
          product_id?: string | null
          quantity?: number
          sku?: string | null
          unit?: string
          updated_at?: string
          vendor_name?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "inventory_items_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "inventory_items_product_org_fk"
            columns: ["product_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "products"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      inventory_location_balances: {
        Row: {
          created_at: string
          inventory_item_id: string
          inventory_location_id: string
          last_decreased_at: string | null
          organization_id: string
          quantity: number
          updated_at: string
          version: number
        }
        Insert: {
          created_at?: string
          inventory_item_id: string
          inventory_location_id: string
          last_decreased_at?: string | null
          organization_id: string
          quantity?: number
          updated_at?: string
          version?: number
        }
        Update: {
          created_at?: string
          inventory_item_id?: string
          inventory_location_id?: string
          last_decreased_at?: string | null
          organization_id?: string
          quantity?: number
          updated_at?: string
          version?: number
        }
        Relationships: [
          {
            foreignKeyName: "inventory_location_balances_inventory_item_id_organization_fkey"
            columns: ["inventory_item_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "inventory_items"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "inventory_location_balances_inventory_location_id_organiza_fkey"
            columns: ["inventory_location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "inventory_locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "inventory_location_balances_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      inventory_locations: {
        Row: {
          active: boolean
          archived_at: string | null
          archived_by: string | null
          created_at: string
          created_by: string | null
          description: string | null
          id: string
          kind: string
          location_type: string
          name: string
          organization_id: string
          parent_id: string | null
          updated_at: string
        }
        Insert: {
          active?: boolean
          archived_at?: string | null
          archived_by?: string | null
          created_at?: string
          created_by?: string | null
          description?: string | null
          id?: string
          kind?: string
          location_type?: string
          name: string
          organization_id: string
          parent_id?: string | null
          updated_at?: string
        }
        Update: {
          active?: boolean
          archived_at?: string | null
          archived_by?: string | null
          created_at?: string
          created_by?: string | null
          description?: string | null
          id?: string
          kind?: string
          location_type?: string
          name?: string
          organization_id?: string
          parent_id?: string | null
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "inventory_locations_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      inventory_price_history: {
        Row: {
          created_at: string
          extended_price: number | null
          id: string
          invoice_id: string
          invoice_item_id: string
          organization_id: string
          package_size: string | null
          product_id: string
          purchase_date: string
          quantity: number
          unit_of_measure: string | null
          unit_price: number | null
          vendor_id: string
          vendor_product_id: string | null
        }
        Insert: {
          created_at?: string
          extended_price?: number | null
          id?: string
          invoice_id: string
          invoice_item_id: string
          organization_id: string
          package_size?: string | null
          product_id: string
          purchase_date: string
          quantity: number
          unit_of_measure?: string | null
          unit_price?: number | null
          vendor_id: string
          vendor_product_id?: string | null
        }
        Update: {
          created_at?: string
          extended_price?: number | null
          id?: string
          invoice_id?: string
          invoice_item_id?: string
          organization_id?: string
          package_size?: string | null
          product_id?: string
          purchase_date?: string
          quantity?: number
          unit_of_measure?: string | null
          unit_price?: number | null
          vendor_id?: string
          vendor_product_id?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "inventory_price_history_invoice_item_org_fk"
            columns: ["invoice_item_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "invoice_items"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "inventory_price_history_invoice_org_fk"
            columns: ["invoice_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "invoices"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "inventory_price_history_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "inventory_price_history_product_org_fk"
            columns: ["product_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "products"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "inventory_price_history_vendor_org_fk"
            columns: ["vendor_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "vendors"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "inventory_price_history_vendor_product_org_fk"
            columns: ["vendor_product_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "vendor_products"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      inventory_replenishment_rules: {
        Row: {
          created_at: string
          created_by: string | null
          enabled: boolean
          id: string
          inventory_item_id: string
          inventory_location_id: string
          minimum_quantity: number
          organization_id: string
          target_quantity: number
          updated_at: string
          updated_by: string | null
        }
        Insert: {
          created_at?: string
          created_by?: string | null
          enabled?: boolean
          id?: string
          inventory_item_id: string
          inventory_location_id: string
          minimum_quantity: number
          organization_id: string
          target_quantity: number
          updated_at?: string
          updated_by?: string | null
        }
        Update: {
          created_at?: string
          created_by?: string | null
          enabled?: boolean
          id?: string
          inventory_item_id?: string
          inventory_location_id?: string
          minimum_quantity?: number
          organization_id?: string
          target_quantity?: number
          updated_at?: string
          updated_by?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "inventory_replenishment_rules_item_org_fk"
            columns: ["inventory_item_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "inventory_items"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "inventory_replenishment_rules_location_org_fk"
            columns: ["inventory_location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "inventory_locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "inventory_replenishment_rules_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      inventory_transfers: {
        Row: {
          created_at: string
          created_by: string
          from_inventory_location_id: string
          id: string
          idempotency_key: string
          inventory_item_id: string
          organization_id: string
          quantity: number
          source: string
          to_inventory_location_id: string
        }
        Insert: {
          created_at?: string
          created_by: string
          from_inventory_location_id: string
          id?: string
          idempotency_key: string
          inventory_item_id: string
          organization_id: string
          quantity: number
          source?: string
          to_inventory_location_id: string
        }
        Update: {
          created_at?: string
          created_by?: string
          from_inventory_location_id?: string
          id?: string
          idempotency_key?: string
          inventory_item_id?: string
          organization_id?: string
          quantity?: number
          source?: string
          to_inventory_location_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "inventory_transfers_from_inventory_location_id_organizatio_fkey"
            columns: ["from_inventory_location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "inventory_locations"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "inventory_transfers_inventory_item_id_organization_id_fkey"
            columns: ["inventory_item_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "inventory_items"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "inventory_transfers_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "inventory_transfers_to_inventory_location_id_organization__fkey"
            columns: ["to_inventory_location_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "inventory_locations"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      invoice_extraction_candidates: {
        Row: {
          candidate_type: string
          confidence_data: Json
          created_at: string
          extraction_run_id: string
          field_data: Json
          id: string
          line_number: number | null
          organization_id: string
          review_status: string
          source_data: Json
          updated_at: string
        }
        Insert: {
          candidate_type: string
          confidence_data?: Json
          created_at?: string
          extraction_run_id: string
          field_data?: Json
          id?: string
          line_number?: number | null
          organization_id: string
          review_status?: string
          source_data?: Json
          updated_at?: string
        }
        Update: {
          candidate_type?: string
          confidence_data?: Json
          created_at?: string
          extraction_run_id?: string
          field_data?: Json
          id?: string
          line_number?: number | null
          organization_id?: string
          review_status?: string
          source_data?: Json
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "invoice_extraction_candidates_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "invoice_extraction_candidates_run_org_fk"
            columns: ["extraction_run_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "invoice_extraction_runs"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      invoice_extraction_runs: {
        Row: {
          attempt_number: number
          completed_at: string | null
          created_at: string
          error_code: string | null
          error_message: string | null
          extractor_name: string | null
          extractor_version: string | null
          id: string
          organization_id: string
          processing_job_id: string
          raw_result: Json | null
          schema_version: string
          started_at: string | null
          status: string
          updated_at: string
          vendor_invoice_id: string
        }
        Insert: {
          attempt_number?: number
          completed_at?: string | null
          created_at?: string
          error_code?: string | null
          error_message?: string | null
          extractor_name?: string | null
          extractor_version?: string | null
          id?: string
          organization_id: string
          processing_job_id: string
          raw_result?: Json | null
          schema_version?: string
          started_at?: string | null
          status?: string
          updated_at?: string
          vendor_invoice_id: string
        }
        Update: {
          attempt_number?: number
          completed_at?: string | null
          created_at?: string
          error_code?: string | null
          error_message?: string | null
          extractor_name?: string | null
          extractor_version?: string | null
          id?: string
          organization_id?: string
          processing_job_id?: string
          raw_result?: Json | null
          schema_version?: string
          started_at?: string | null
          status?: string
          updated_at?: string
          vendor_invoice_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "invoice_extraction_runs_job_org_fk"
            columns: ["processing_job_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "invoice_processing_jobs"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "invoice_extraction_runs_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "invoice_extraction_runs_source_org_fk"
            columns: ["vendor_invoice_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "vendor_invoices"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      invoice_items: {
        Row: {
          category: string | null
          created_at: string
          description: string
          id: string
          invoice_id: string
          line_number: number | null
          manufacturer: string | null
          organization_id: string
          package_size: string | null
          product_id: string | null
          product_match_decided_at: string | null
          product_match_source: string | null
          quantity: number
          review_status: string
          sku: string | null
          total_price: number | null
          unit_of_measure: string | null
          unit_price: number | null
          updated_at: string
          vendor_product_id: string | null
        }
        Insert: {
          category?: string | null
          created_at?: string
          description: string
          id?: string
          invoice_id: string
          line_number?: number | null
          manufacturer?: string | null
          organization_id: string
          package_size?: string | null
          product_id?: string | null
          product_match_decided_at?: string | null
          product_match_source?: string | null
          quantity: number
          review_status?: string
          sku?: string | null
          total_price?: number | null
          unit_of_measure?: string | null
          unit_price?: number | null
          updated_at?: string
          vendor_product_id?: string | null
        }
        Update: {
          category?: string | null
          created_at?: string
          description?: string
          id?: string
          invoice_id?: string
          line_number?: number | null
          manufacturer?: string | null
          organization_id?: string
          package_size?: string | null
          product_id?: string | null
          product_match_decided_at?: string | null
          product_match_source?: string | null
          quantity?: number
          review_status?: string
          sku?: string | null
          total_price?: number | null
          unit_of_measure?: string | null
          unit_price?: number | null
          updated_at?: string
          vendor_product_id?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "invoice_items_invoice_id_fkey"
            columns: ["invoice_id"]
            isOneToOne: false
            referencedRelation: "invoices"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "invoice_items_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "invoice_items_product_org_fk"
            columns: ["product_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "products"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "invoice_items_vendor_product_org_fk"
            columns: ["vendor_product_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "vendor_products"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      invoice_line_items: {
        Row: {
          created_at: string
          description: string | null
          id: string
          invoice_id: string
          line_total: number | null
          organization_id: string
          product_id: string | null
          quantity: number | null
          unit_price: number | null
        }
        Insert: {
          created_at?: string
          description?: string | null
          id?: string
          invoice_id: string
          line_total?: number | null
          organization_id: string
          product_id?: string | null
          quantity?: number | null
          unit_price?: number | null
        }
        Update: {
          created_at?: string
          description?: string | null
          id?: string
          invoice_id?: string
          line_total?: number | null
          organization_id?: string
          product_id?: string | null
          quantity?: number | null
          unit_price?: number | null
        }
        Relationships: [
          {
            foreignKeyName: "invoice_line_items_invoice_id_fkey"
            columns: ["invoice_id"]
            isOneToOne: false
            referencedRelation: "invoices"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "invoice_line_items_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "invoice_line_items_product_id_fkey"
            columns: ["product_id"]
            isOneToOne: false
            referencedRelation: "products"
            referencedColumns: ["id"]
          },
        ]
      }
      invoice_processing_jobs: {
        Row: {
          created_at: string
          document_page_count: number | null
          document_processing_duration_ms: number | null
          document_text_status: string
          extraction_error: string | null
          extraction_provider: string | null
          extraction_result: Json | null
          id: string
          invoice_id: string
          ocr_provider: string | null
          ocr_required: boolean
          organization_id: string
          raw_extracted_text: string | null
          status: string
          updated_at: string
        }
        Insert: {
          created_at?: string
          document_page_count?: number | null
          document_processing_duration_ms?: number | null
          document_text_status?: string
          extraction_error?: string | null
          extraction_provider?: string | null
          extraction_result?: Json | null
          id?: string
          invoice_id: string
          ocr_provider?: string | null
          ocr_required?: boolean
          organization_id: string
          raw_extracted_text?: string | null
          status?: string
          updated_at?: string
        }
        Update: {
          created_at?: string
          document_page_count?: number | null
          document_processing_duration_ms?: number | null
          document_text_status?: string
          extraction_error?: string | null
          extraction_provider?: string | null
          extraction_result?: Json | null
          id?: string
          invoice_id?: string
          ocr_provider?: string | null
          ocr_required?: boolean
          organization_id?: string
          raw_extracted_text?: string | null
          status?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "invoice_processing_jobs_invoice_id_fkey"
            columns: ["invoice_id"]
            isOneToOne: true
            referencedRelation: "vendor_invoices"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "invoice_processing_jobs_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      invoices: {
        Row: {
          created_at: string
          currency_code: string | null
          document_type: string
          id: string
          invoice_date: string | null
          invoice_number: string | null
          invoice_total: number | null
          order_date: string | null
          order_number: string | null
          organization_id: string
          payment_terms: string | null
          posted_at: string | null
          processing_status: string
          purchase_order_number: string | null
          reviewed_at: string | null
          reviewed_by: string | null
          shipping_amount: number | null
          source_file_id: string | null
          subtotal: number | null
          tax_amount: number | null
          total: number | null
          total_amount: number | null
          updated_at: string
          vendor_id: string | null
          vendor_identity_reviewed: boolean
          vendor_name: string | null
        }
        Insert: {
          created_at?: string
          currency_code?: string | null
          document_type?: string
          id?: string
          invoice_date?: string | null
          invoice_number?: string | null
          invoice_total?: number | null
          order_date?: string | null
          order_number?: string | null
          organization_id: string
          payment_terms?: string | null
          posted_at?: string | null
          processing_status?: string
          purchase_order_number?: string | null
          reviewed_at?: string | null
          reviewed_by?: string | null
          shipping_amount?: number | null
          source_file_id?: string | null
          subtotal?: number | null
          tax_amount?: number | null
          total?: number | null
          total_amount?: number | null
          updated_at?: string
          vendor_id?: string | null
          vendor_identity_reviewed?: boolean
          vendor_name?: string | null
        }
        Update: {
          created_at?: string
          currency_code?: string | null
          document_type?: string
          id?: string
          invoice_date?: string | null
          invoice_number?: string | null
          invoice_total?: number | null
          order_date?: string | null
          order_number?: string | null
          organization_id?: string
          payment_terms?: string | null
          posted_at?: string | null
          processing_status?: string
          purchase_order_number?: string | null
          reviewed_at?: string | null
          reviewed_by?: string | null
          shipping_amount?: number | null
          source_file_id?: string | null
          subtotal?: number | null
          tax_amount?: number | null
          total?: number | null
          total_amount?: number | null
          updated_at?: string
          vendor_id?: string | null
          vendor_identity_reviewed?: boolean
          vendor_name?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "invoices_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "invoices_source_file_id_fkey"
            columns: ["source_file_id"]
            isOneToOne: true
            referencedRelation: "vendor_invoices"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "invoices_vendor_id_fkey"
            columns: ["vendor_id"]
            isOneToOne: false
            referencedRelation: "vendors"
            referencedColumns: ["id"]
          },
        ]
      }
      locations: {
        Row: {
          active: boolean
          created_at: string
          id: string
          name: string
          organization_id: string
          updated_at: string
        }
        Insert: {
          active?: boolean
          created_at?: string
          id?: string
          name: string
          organization_id: string
          updated_at?: string
        }
        Update: {
          active?: boolean
          created_at?: string
          id?: string
          name?: string
          organization_id?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "locations_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      organization_invites: {
        Row: {
          accepted_at: string | null
          created_at: string
          default_location_id: string | null
          default_team_id: string | null
          expires_at: string
          id: string
          invited_by: string | null
          invited_email: string
          invited_name: string | null
          invited_role: Database["public"]["Enums"]["org_role"]
          organization_id: string
          revoked_at: string | null
          token_hash: string
        }
        Insert: {
          accepted_at?: string | null
          created_at?: string
          default_location_id?: string | null
          default_team_id?: string | null
          expires_at: string
          id?: string
          invited_by?: string | null
          invited_email: string
          invited_name?: string | null
          invited_role?: Database["public"]["Enums"]["org_role"]
          organization_id: string
          revoked_at?: string | null
          token_hash: string
        }
        Update: {
          accepted_at?: string | null
          created_at?: string
          default_location_id?: string | null
          default_team_id?: string | null
          expires_at?: string
          id?: string
          invited_by?: string | null
          invited_email?: string
          invited_name?: string | null
          invited_role?: Database["public"]["Enums"]["org_role"]
          organization_id?: string
          revoked_at?: string | null
          token_hash?: string
        }
        Relationships: [
          {
            foreignKeyName: "organization_invites_default_location_id_fkey"
            columns: ["default_location_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "organization_invites_default_team_id_fkey"
            columns: ["default_team_id"]
            isOneToOne: false
            referencedRelation: "teams"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "organization_invites_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      organization_memberships: {
        Row: {
          active: boolean
          created_at: string
          default_location_id: string | null
          default_team_id: string | null
          id: string
          invited_by: string | null
          joined_at: string
          organization_id: string
          role: Database["public"]["Enums"]["org_role"]
          updated_at: string
          user_id: string
        }
        Insert: {
          active?: boolean
          created_at?: string
          default_location_id?: string | null
          default_team_id?: string | null
          id?: string
          invited_by?: string | null
          joined_at?: string
          organization_id: string
          role: Database["public"]["Enums"]["org_role"]
          updated_at?: string
          user_id: string
        }
        Update: {
          active?: boolean
          created_at?: string
          default_location_id?: string | null
          default_team_id?: string | null
          id?: string
          invited_by?: string | null
          joined_at?: string
          organization_id?: string
          role?: Database["public"]["Enums"]["org_role"]
          updated_at?: string
          user_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "om_default_location_fk"
            columns: ["default_location_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "om_default_team_fk"
            columns: ["default_team_id"]
            isOneToOne: false
            referencedRelation: "teams"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "organization_memberships_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      organizations: {
        Row: {
          created_at: string
          created_by: string | null
          id: string
          name: string
          updated_at: string
        }
        Insert: {
          created_at?: string
          created_by?: string | null
          id?: string
          name: string
          updated_at?: string
        }
        Update: {
          created_at?: string
          created_by?: string | null
          id?: string
          name?: string
          updated_at?: string
        }
        Relationships: []
      }
      product_aliases: {
        Row: {
          alias: string
          created_at: string
          id: string
          normalized_alias: string
          organization_id: string
          product_id: string
        }
        Insert: {
          alias: string
          created_at?: string
          id?: string
          normalized_alias: string
          organization_id: string
          product_id: string
        }
        Update: {
          alias?: string
          created_at?: string
          id?: string
          normalized_alias?: string
          organization_id?: string
          product_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "product_aliases_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "product_aliases_product_id_fkey"
            columns: ["product_id"]
            isOneToOne: false
            referencedRelation: "products"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "product_aliases_product_org_fk"
            columns: ["product_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "products"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      product_categories: {
        Row: {
          active: boolean
          created_at: string
          id: string
          name: string
          normalized_name: string
          organization_id: string
          parent_category_id: string | null
          updated_at: string
        }
        Insert: {
          active?: boolean
          created_at?: string
          id?: string
          name: string
          normalized_name: string
          organization_id: string
          parent_category_id?: string | null
          updated_at?: string
        }
        Update: {
          active?: boolean
          created_at?: string
          id?: string
          name?: string
          normalized_name?: string
          organization_id?: string
          parent_category_id?: string | null
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "product_categories_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "product_categories_parent_category_id_fkey"
            columns: ["parent_category_id"]
            isOneToOne: false
            referencedRelation: "product_categories"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "product_categories_parent_org_fk"
            columns: ["parent_category_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "product_categories"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      products: {
        Row: {
          active: boolean
          approved: boolean
          catalog_product_id: string | null
          category_id: string | null
          created_at: string
          description: string | null
          id: string
          internal_item_code: string | null
          manufacturer: string | null
          name: string
          normalized_name: string
          organization_id: string
          pack_size: string | null
          preferred_vendor_id: string | null
          staff_requestable: boolean
          unit: string | null
          unit_of_measure: string | null
          updated_at: string
          vendor_item_number: string | null
        }
        Insert: {
          active?: boolean
          approved?: boolean
          catalog_product_id?: string | null
          category_id?: string | null
          created_at?: string
          description?: string | null
          id?: string
          internal_item_code?: string | null
          manufacturer?: string | null
          name: string
          normalized_name: string
          organization_id: string
          pack_size?: string | null
          preferred_vendor_id?: string | null
          staff_requestable?: boolean
          unit?: string | null
          unit_of_measure?: string | null
          updated_at?: string
          vendor_item_number?: string | null
        }
        Update: {
          active?: boolean
          approved?: boolean
          catalog_product_id?: string | null
          category_id?: string | null
          created_at?: string
          description?: string | null
          id?: string
          internal_item_code?: string | null
          manufacturer?: string | null
          name?: string
          normalized_name?: string
          organization_id?: string
          pack_size?: string | null
          preferred_vendor_id?: string | null
          staff_requestable?: boolean
          unit?: string | null
          unit_of_measure?: string | null
          updated_at?: string
          vendor_item_number?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "products_catalog_product_fk"
            columns: ["catalog_product_id"]
            isOneToOne: false
            referencedRelation: "catalog_products"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "products_category_id_fkey"
            columns: ["category_id"]
            isOneToOne: false
            referencedRelation: "product_categories"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "products_category_org_fk"
            columns: ["category_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "product_categories"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "products_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "products_preferred_vendor_id_fkey"
            columns: ["preferred_vendor_id"]
            isOneToOne: false
            referencedRelation: "vendors"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "products_vendor_org_fk"
            columns: ["preferred_vendor_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "vendors"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      profiles: {
        Row: {
          created_at: string
          email: string | null
          full_name: string | null
          id: string
          updated_at: string
        }
        Insert: {
          created_at?: string
          email?: string | null
          full_name?: string | null
          id: string
          updated_at?: string
        }
        Update: {
          created_at?: string
          email?: string | null
          full_name?: string | null
          id?: string
          updated_at?: string
        }
        Relationships: []
      }
      supply_request_items: {
        Row: {
          catalog_concept_id: string | null
          catalog_product_id: string | null
          catalog_vendor_product_id: string | null
          created_at: string
          free_text_item: string | null
          id: string
          inventory_item_id: string | null
          organization_id: string
          product_id: string | null
          quantity: number
          required_certification_codes: string[] | null
          substitution_policy: string | null
          supply_request_id: string
          unit: string | null
          updated_at: string
          vendor_product_id: string | null
        }
        Insert: {
          catalog_concept_id?: string | null
          catalog_product_id?: string | null
          catalog_vendor_product_id?: string | null
          created_at?: string
          free_text_item?: string | null
          id?: string
          inventory_item_id?: string | null
          organization_id: string
          product_id?: string | null
          quantity: number
          required_certification_codes?: string[] | null
          substitution_policy?: string | null
          supply_request_id: string
          unit?: string | null
          updated_at?: string
          vendor_product_id?: string | null
        }
        Update: {
          catalog_concept_id?: string | null
          catalog_product_id?: string | null
          catalog_vendor_product_id?: string | null
          created_at?: string
          free_text_item?: string | null
          id?: string
          inventory_item_id?: string | null
          organization_id?: string
          product_id?: string | null
          quantity?: number
          required_certification_codes?: string[] | null
          substitution_policy?: string | null
          supply_request_id?: string
          unit?: string | null
          updated_at?: string
          vendor_product_id?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "supply_request_items_catalog_vendor_product_fk"
            columns: ["catalog_vendor_product_id"]
            isOneToOne: false
            referencedRelation: "catalog_vendor_products"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "supply_request_items_inventory_org_fk"
            columns: ["inventory_item_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "inventory_items"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "supply_request_items_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "supply_request_items_product_org_fk"
            columns: ["product_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "products"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "supply_request_items_request_org_fk"
            columns: ["supply_request_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "supply_requests"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "supply_request_items_vendor_product_org_fk"
            columns: ["vendor_product_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "vendor_products"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      supply_request_updates: {
        Row: {
          author_id: string | null
          compound_action: string | null
          created_at: string
          event_kind: string | null
          id: string
          internal_note: string | null
          organization_id: string
          staff_visible_note: string | null
          status_from:
            | Database["public"]["Enums"]["supply_request_status"]
            | null
          status_to: Database["public"]["Enums"]["supply_request_status"] | null
          supply_request_id: string
        }
        Insert: {
          author_id?: string | null
          compound_action?: string | null
          created_at?: string
          event_kind?: string | null
          id?: string
          internal_note?: string | null
          organization_id: string
          staff_visible_note?: string | null
          status_from?:
            | Database["public"]["Enums"]["supply_request_status"]
            | null
          status_to?:
            | Database["public"]["Enums"]["supply_request_status"]
            | null
          supply_request_id: string
        }
        Update: {
          author_id?: string | null
          compound_action?: string | null
          created_at?: string
          event_kind?: string | null
          id?: string
          internal_note?: string | null
          organization_id?: string
          staff_visible_note?: string | null
          status_from?:
            | Database["public"]["Enums"]["supply_request_status"]
            | null
          status_to?:
            | Database["public"]["Enums"]["supply_request_status"]
            | null
          supply_request_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "supply_request_updates_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "supply_request_updates_supply_request_id_fkey"
            columns: ["supply_request_id"]
            isOneToOne: false
            referencedRelation: "supply_requests"
            referencedColumns: ["id"]
          },
        ]
      }
      supply_requests: {
        Row: {
          assigned_to: string | null
          created_at: string
          free_text_item: string | null
          id: string
          location_id: string | null
          notes: string | null
          ordered_at: string | null
          organization_id: string
          product_id: string | null
          quantity: number | null
          received_at: string | null
          request_type: Database["public"]["Enums"]["supply_request_type"]
          requested_by: string
          status: Database["public"]["Enums"]["supply_request_status"]
          team_id: string | null
          updated_at: string
          vendor_id: string | null
        }
        Insert: {
          assigned_to?: string | null
          created_at?: string
          free_text_item?: string | null
          id?: string
          location_id?: string | null
          notes?: string | null
          ordered_at?: string | null
          organization_id: string
          product_id?: string | null
          quantity?: number | null
          received_at?: string | null
          request_type: Database["public"]["Enums"]["supply_request_type"]
          requested_by: string
          status?: Database["public"]["Enums"]["supply_request_status"]
          team_id?: string | null
          updated_at?: string
          vendor_id?: string | null
        }
        Update: {
          assigned_to?: string | null
          created_at?: string
          free_text_item?: string | null
          id?: string
          location_id?: string | null
          notes?: string | null
          ordered_at?: string | null
          organization_id?: string
          product_id?: string | null
          quantity?: number | null
          received_at?: string | null
          request_type?: Database["public"]["Enums"]["supply_request_type"]
          requested_by?: string
          status?: Database["public"]["Enums"]["supply_request_status"]
          team_id?: string | null
          updated_at?: string
          vendor_id?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "supply_requests_location_id_fkey"
            columns: ["location_id"]
            isOneToOne: false
            referencedRelation: "locations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "supply_requests_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "supply_requests_product_id_fkey"
            columns: ["product_id"]
            isOneToOne: false
            referencedRelation: "products"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "supply_requests_team_id_fkey"
            columns: ["team_id"]
            isOneToOne: false
            referencedRelation: "teams"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "supply_requests_vendor_id_fkey"
            columns: ["vendor_id"]
            isOneToOne: false
            referencedRelation: "vendors"
            referencedColumns: ["id"]
          },
        ]
      }
      teams: {
        Row: {
          active: boolean
          created_at: string
          id: string
          name: string
          organization_id: string
          updated_at: string
        }
        Insert: {
          active?: boolean
          created_at?: string
          id?: string
          name: string
          organization_id: string
          updated_at?: string
        }
        Update: {
          active?: boolean
          created_at?: string
          id?: string
          name?: string
          organization_id?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "teams_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      vendor_identity_signatures: {
        Row: {
          active: boolean
          created_at: string
          id: string
          normalized_value: string
          organization_id: string
          signature_type: string
          updated_at: string
          vendor_id: string
        }
        Insert: {
          active?: boolean
          created_at?: string
          id?: string
          normalized_value: string
          organization_id: string
          signature_type: string
          updated_at?: string
          vendor_id: string
        }
        Update: {
          active?: boolean
          created_at?: string
          id?: string
          normalized_value?: string
          organization_id?: string
          signature_type?: string
          updated_at?: string
          vendor_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "vendor_identity_signatures_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "vendor_identity_signatures_vendor_org_fk"
            columns: ["vendor_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "vendors"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      vendor_invoices: {
        Row: {
          created_at: string
          file_size: number
          id: string
          mime_type: string
          organization_id: string
          original_filename: string
          status: string
          storage_path: string
          uploaded_by: string
        }
        Insert: {
          created_at?: string
          file_size: number
          id?: string
          mime_type: string
          organization_id: string
          original_filename: string
          status?: string
          storage_path: string
          uploaded_by: string
        }
        Update: {
          created_at?: string
          file_size?: number
          id?: string
          mime_type?: string
          organization_id?: string
          original_filename?: string
          status?: string
          storage_path?: string
          uploaded_by?: string
        }
        Relationships: [
          {
            foreignKeyName: "vendor_invoices_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
      vendor_products: {
        Row: {
          active: boolean
          catalog_vendor_product_id: string | null
          created_at: string
          id: string
          manufacturer_sku: string | null
          organization_id: string
          package_size: string | null
          product_id: string
          unit_of_measure: string | null
          updated_at: string
          vendor_id: string
          vendor_sku: string
        }
        Insert: {
          active?: boolean
          catalog_vendor_product_id?: string | null
          created_at?: string
          id?: string
          manufacturer_sku?: string | null
          organization_id: string
          package_size?: string | null
          product_id: string
          unit_of_measure?: string | null
          updated_at?: string
          vendor_id: string
          vendor_sku: string
        }
        Update: {
          active?: boolean
          catalog_vendor_product_id?: string | null
          created_at?: string
          id?: string
          manufacturer_sku?: string | null
          organization_id?: string
          package_size?: string | null
          product_id?: string
          unit_of_measure?: string | null
          updated_at?: string
          vendor_id?: string
          vendor_sku?: string
        }
        Relationships: [
          {
            foreignKeyName: "vendor_products_catalog_vendor_product_fk"
            columns: ["catalog_vendor_product_id"]
            isOneToOne: false
            referencedRelation: "catalog_vendor_products"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "vendor_products_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "vendor_products_product_org_fk"
            columns: ["product_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "products"
            referencedColumns: ["id", "organization_id"]
          },
          {
            foreignKeyName: "vendor_products_vendor_org_fk"
            columns: ["vendor_id", "organization_id"]
            isOneToOne: false
            referencedRelation: "vendors"
            referencedColumns: ["id", "organization_id"]
          },
        ]
      }
      vendors: {
        Row: {
          account_number: string | null
          active: boolean
          catalog_vendor_id: string | null
          contact_name: string | null
          created_at: string
          email: string | null
          id: string
          name: string
          normalized_name: string
          notes: string | null
          organization_id: string
          phone: string | null
          updated_at: string
          website: string | null
        }
        Insert: {
          account_number?: string | null
          active?: boolean
          catalog_vendor_id?: string | null
          contact_name?: string | null
          created_at?: string
          email?: string | null
          id?: string
          name: string
          normalized_name: string
          notes?: string | null
          organization_id: string
          phone?: string | null
          updated_at?: string
          website?: string | null
        }
        Update: {
          account_number?: string | null
          active?: boolean
          catalog_vendor_id?: string | null
          contact_name?: string | null
          created_at?: string
          email?: string | null
          id?: string
          name?: string
          normalized_name?: string
          notes?: string | null
          organization_id?: string
          phone?: string | null
          updated_at?: string
          website?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "vendors_catalog_vendor_fk"
            columns: ["catalog_vendor_id"]
            isOneToOne: false
            referencedRelation: "catalog_vendors"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "vendors_organization_id_fkey"
            columns: ["organization_id"]
            isOneToOne: false
            referencedRelation: "organizations"
            referencedColumns: ["id"]
          },
        ]
      }
    }
    Views: {
      [_ in never]: never
    }
    Functions: {
      apply_inventory_location_delta: {
        Args: {
          _delta: number
          _idempotency_key?: string
          _inventory_item_id: string
          _inventory_location_id: string
          _organization_id: string
          _reason: string
          _source_invoice_id?: string
          _source_invoice_item_id?: string
          _source_type: string
        }
        Returns: Json
      }
      cancel_submitted_supply_request: {
        Args: {
          _organization_id: string
          _request_id: string
        }
        Returns: Json
      }
      claim_notification_deliveries: {
        Args: { _limit?: number; _lease_seconds?: number; _now?: string }
        Returns: { delivery_id: string; claim_token: string; attempt: number; channel: string; event_type: string; recipient_email: string; context: Json }[]
      }
      complete_notification_delivery: {
        Args: {
          _delivery_id: string
          _claim_token: string
          _outcome: string
          _provider?: string | null
          _provider_message_id?: string | null
          _error?: string | null
          _provider_metadata?: Json | null
          _now?: string
        }
        Returns: string
      }
      dispatch_notification_events: {
        Args: { _limit?: number; _now?: string }
        Returns: number
      }
      enqueue_due_notification_digests: {
        Args: { _now?: string }
        Returns: number
      }
      get_organization_notification_settings: {
        Args: { _organization_id: string }
        Returns: Json
      }
      set_organization_notification_sending: {
        Args: { _organization_id: string; _enabled: boolean }
        Returns: boolean
      }
      update_organization_notification_settings: {
        Args: {
          _organization_id: string
          _digest_enabled: boolean
          _digest_frequency: string
          _digest_send_hour: number
          _digest_weekday: number
          _timezone: string
        }
        Returns: Json
      }
      list_receiving_destinations: {
        Args: { _organization_id: string }
        Returns: { id: string; name: string; kind: string }[]
      }
      list_supply_request_receipts: {
        Args: { _organization_id: string; _request_ids: string[] }
        Returns: {
          supply_request_id: string
          supply_request_update_id: string
          inventory_location_id: string | null
          destination_name: string
          destination_kind: string
          received_at: string
          compound_action: string | null
        }[]
      }
      get_request_workflow_profile: {
        Args: { _organization_id: string }
        Returns: string
      }
      get_organization_request_workflow_settings: {
        Args: { _organization_id: string }
        Returns: Json
      }
      update_organization_request_workflow_settings: {
        Args: { _organization_id: string; _workflow_profile: string }
        Returns: Json
      }
      approve_and_order_supply_request: {
        Args: {
          _organization_id: string
          _request_id: string
          _staff_visible_note?: string
          _internal_note?: string
          _expected_updated_at?: string
        }
        Returns: Json
      }
      receive_supply_request: {
        Args: {
          _organization_id: string
          _request_id: string
          _staff_visible_note?: string
          _internal_note?: string
          _inventory_location_id?: string
        }
        Returns: Json
      }
      receive_and_complete_supply_request: {
        Args: {
          _organization_id: string
          _request_id: string
          _staff_visible_note?: string
          _internal_note?: string
          _inventory_location_id?: string
        }
        Returns: Json
      }
      ensure_inventory_unassigned_location: {
        Args: { _organization_id: string }
        Returns: string
      }
      get_inventory_count_location: {
        Args: { _inventory_location_id: string; _organization_id: string }
        Returns: Json
      }
      get_product_price_intelligence: {
        Args: { _organization_id: string; _product_id: string }
        Returns: Json
      }
      get_budget_purchasing_overview: {
        Args: { _organization_id: string }
        Returns: Json
      }
      get_budget_lineage: {
        Args: { _organization_id: string; _budget_id: string }
        Returns: Json
      }
      get_financial_spend_summary: {
        Args: { _organization_id: string; _budget_id?: string | null; _as_of?: string | null }
        Returns: Json
      }
      get_financial_spend_series: {
        Args: { _organization_id: string; _from: string; _to: string }
        Returns: Json
      }
      list_financial_vendor_spend: {
        Args: { _organization_id: string; _from: string; _to: string; _limit?: number; _offset?: number }
        Returns: Json
      }
      list_financial_product_spend: {
        Args: { _organization_id: string; _from: string; _to: string; _sort?: string; _limit?: number; _offset?: number }
        Returns: Json
      }
      list_financial_commitments: {
        Args: { _organization_id: string; _from: string; _to: string; _bucket?: string; _limit?: number; _offset?: number }
        Returns: Json
      }
      list_financial_spend_documents: {
        Args: {
          _organization_id: string
          _from: string
          _to: string
          _filter?: string
          _value?: string | null
          _limit?: number
          _cursor_spend_date?: string | null
          _cursor_invoice_id?: string | null
        }
        Returns: Json
      }
      get_financial_document_detail: {
        Args: { _organization_id: string; _invoice_id: string }
        Returns: Json
      }
      list_financial_product_lines: {
        Args: {
          _organization_id: string
          _product_id: string | null
          _from: string
          _to: string
          _limit?: number
          _cursor_spend_date?: string | null
          _cursor_item_id?: string | null
        }
        Returns: Json
      }
      list_financial_document_removals: {
        Args: { _organization_id: string; _limit?: number; _cursor_removed_at?: string | null; _cursor_id?: string | null }
        Returns: Json
      }
      remove_posted_financial_document: {
        Args: {
          _organization_id: string
          _source_file_id: string
          _expected_posted_at: string
          _confirmation: string
          _reason: string
        }
        Returns: Json
      }
      get_price_intelligence_overview: {
        Args: { _organization_id: string }
        Returns: Json
      }
      list_price_intelligence_products: {
        Args: {
          _organization_id: string
          _sort?: string
          _filter?: string
          _vendor_id?: string | null
          _cursor?: Json | null
          _limit?: number
          _scan_limit?: number
        }
        Returns: Json
      }
      get_price_intelligence_summary: {
        Args: { _organization_id: string }
        Returns: Json
      }
      get_product_vendor_price_history: {
        Args: {
          _organization_id: string
          _product_id?: string | null
          _inventory_item_id?: string | null
          _cursor?: Json | null
          _limit?: number
        }
        Returns: Json
      }
      get_supply_request_price_context: {
        Args: { _organization_id: string; _request_id: string }
        Returns: Json
      }
      get_budget_summary: {
        Args: { _organization_id: string; _budget_id: string }
        Returns: { budget_id: string; budget_name: string; period_start: string; period_end: string; budget_amount: number; actual_spend: number; committed_spend: number; available_amount: number; remaining_amount: number; posted_invoice_count: number; active_commitment_count: number; incomplete_commitment_count: number }[]
      }

      get_staff_product_discovery: {
        Args: { _limit?: number; _organization_id: string }
        Returns: {
          section: string
          section_rank: number
          catalog_vendor_product_id: string
          identity_source: string
          inventory_item_id: string
          manufacturer: string
          package_display: string
          package_status: string
          product_id: string
          product_name: string
          result_key: string
          vendor_name: string
          vendor_product_id: string
          vendor_sku: string
          variant_detail: string
          unit: string
          pack_size: string
          is_saved: boolean
          approved_request_count: number
          last_approved_at: string
          purchase_count: number
          last_purchased_at: string
        }[]
      }
      get_supply_request_budget_impact: {
        Args: { _organization_id: string; _request_id: string }
        Returns: { request_id: string; request_status: Database["public"]["Enums"]["supply_request_status"]; estimated_amount: number; pricing_status: string; total_item_count: number; priced_item_count: number; commitment_status: string | null; commitment_release_reason: string | null; budget_id: string | null; budget_name: string | null; budget_amount: number | null; actual_spend: number | null; committed_spend: number | null; available_amount: number | null; projected_available_after_approval: number | null }[]
      }
      get_supply_request_inventory_identities: {
        Args: { _inventory_item_ids: string[]; _organization_id: string }
        Returns: {
          active: boolean
          id: string
          manufacturer: string
          name: string
          sku: string
          unit: string
          vendor_name: string
        }[]
      }
      inventory_apply_balance_delta: {
        Args: {
          _delta: number
          _inventory_item_id: string
          _inventory_location_id: string
          _organization_id: string
        }
        Returns: Json
      }
      issue_inventory_location_label: {
        Args: { _inventory_location_id: string; _organization_id: string }
        Returns: Json
      }
      list_countable_inventory_locations: {
        Args: { _organization_id: string }
        Returns: {
          inventory_location_id: string
          last_counted_at: string
          name: string
        }[]
      }
      list_inventory_location_count_status: {
        Args: { _organization_id: string }
        Returns: {
          active_label_count: number
          inventory_location_id: string
          last_counted_at: string
          last_label_issued_at: string
        }[]
      }
      get_inventory_count_session: {
        Args: { _count_session_id: string; _organization_id: string }
        Returns: Json
      }
      get_inventory_count_freshness: {
        Args: {
          _inventory_location_id?: string
          _limit?: number
          _organization_id: string
        }
        Returns: Json
      }
      get_invoice_source_provenance: {
        Args: { _organization_id: string; _source_file_id: string }
        Returns: Json
      }
      get_invoice_upload_batch: {
        Args: { _batch_id: string; _organization_id: string }
        Returns: Json
      }
      get_inventory_count_policy: {
        Args: { _organization_id: string }
        Returns: Json
      }
      get_inventory_overview: {
        Args: { _attention_limit?: number; _organization_id: string }
        Returns: Json
      }
      get_inventory_replenishment_summary: {
        Args: { _organization_id: string }
        Returns: Json
      }
      list_inventory_location_replenishment_rules: {
        Args: {
          _after_id?: string
          _after_item?: string
          _inventory_location_id: string
          _limit?: number
          _organization_id: string
        }
        Returns: Json[]
      }
      list_inventory_replenishment: {
        Args: {
          _after_id?: string
          _after_item?: string
          _after_location?: string
          _after_rank?: number
          _inventory_location_id?: string
          _limit?: number
          _organization_id: string
          _view?: string
        }
        Returns: {
          available_quantity: number
          category: string
          current_quantity: number
          donors: Json
          enabled: boolean
          external_quantity: number
          inactive_reason: string | null
          inventory_item_id: string
          inventory_location_id: string
          item_active: boolean
          item_name: string
          item_unit: string
          last_counted_at: string | null
          location_active: boolean
          location_count_state: string | null
          location_name: string
          minimum_quantity: number
          move_quantity: number
          not_stocked_here: boolean
          open_approved_request_count: number
          open_ordered_request_count: number
          open_request_count: number
          organization_quantity: number
          other_short_location_count: number
          rule_id: string
          shortage_quantity: number
          sort_item: string
          sort_location: string
          sort_rank: number
          target_quantity: number
          unassigned_quantity: number
          updated_at: string
        }[]
      }
      get_inventory_workspace_location: {
        Args: { _inventory_location_id: string; _organization_id: string }
        Returns: Json
      }
      list_inventory_workspace_item_balances: {
        Args: { _inventory_item_id: string; _organization_id: string }
        Returns: Json
      }
      list_inventory_workspace_items: {
        Args: {
          _after_id?: string
          _after_name?: string
          _category?: string
          _limit?: number
          _organization_id: string
          _search?: string
          _status?: string
          _stock_status?: string
        }
        Returns: {
          active: boolean
          category: string
          description: string
          inventory_item_id: string
          manufacturer: string
          name: string
          par_level: number
          physical_location_count: number
          physical_quantity: number
          quantity: number
          single_physical_location_name: string
          sku: string
          sort_name: string
          stock_status: string
          unassigned_quantity: number
          unit: string
          vendor_name: string
        }[]
      }
      list_inventory_workspace_location_stock: {
        Args: {
          _after_id?: string
          _after_name?: string
          _inventory_location_id: string
          _limit?: number
          _organization_id: string
        }
        Returns: {
          inventory_item_id: string
          item_active: boolean
          last_counted_at: string
          name: string
          organization_par_level: number
          organization_quantity: number
          organization_stock_status: string
          quantity: number
          sku: string
          sort_name: string
          unit: string
        }[]
      }
      list_inventory_adjustment_history: {
        Args: {
          _after_created_at?: string
          _after_id?: string
          _created_before?: string
          _created_by?: string
          _created_from?: string
          _inventory_item_id?: string
          _inventory_location_id?: string
          _limit?: number
          _organization_id: string
          _reason?: string
        }
        Returns: {
          adjustment_amount: number
          adjustment_id: string
          created_at: string
          created_by: string
          created_by_name: string
          inventory_item_id: string
          inventory_location_id: string | null
          item_name: string
          item_sku: string | null
          item_unit: string
          location_name: string | null
          new_quantity: number
          previous_quantity: number
          reason: string
          source_type: string | null
        }[]
      }
      list_inventory_count_history: {
        Args: {
          _after_id?: string
          _after_submitted_at?: string
          _changed_only?: boolean
          _counted_by?: string
          _inventory_location_id?: string
          _limit?: number
          _organization_id: string
          _submitted_before?: string
          _submitted_from?: string
        }
        Returns: {
          changed_count: number
          correction_summary: Json
          count_session_id: string
          counted_by: string
          counted_by_name: string
          inventory_location_id: string
          line_count: number
          location_active: boolean
          location_name: string
          submitted_at: string
        }[]
      }
      list_inventory_transfer_history: {
        Args: {
          _after_created_at?: string
          _after_id?: string
          _created_before?: string
          _created_by?: string
          _created_from?: string
          _inventory_item_id?: string
          _inventory_location_id?: string
          _limit?: number
          _organization_id: string
        }
        Returns: {
          created_at: string
          created_by: string
          created_by_name: string
          from_location_id: string
          from_location_name: string
          inventory_item_id: string
          item_name: string
          item_sku: string | null
          item_unit: string
          quantity: number
          to_location_id: string
          to_location_name: string
          transfer_id: string
        }[]
      }
      list_inventory_workspace_locations: {
        Args: {
          _after_id?: string
          _after_name?: string
          _after_sort_group?: number
          _limit?: number
          _organization_id: string
          _status?: string
        }
        Returns: {
          active: boolean
          active_label_count: number
          countable_item_count: number
          description: string
          inventory_location_id: string
          kind: string
          last_counted_at: string
          last_counted_by_name: string
          last_label_issued_at: string
          name: string
          sort_group: number
          sort_name: string
          stocked_item_count: number
        }[]
      }
      remove_staff_saved_product: {
        Args: {
          _catalog_vendor_product_id?: string
          _inventory_item_id?: string
          _organization_id: string
          _product_id?: string
        }
        Returns: {
          identity_key: string
          removed: boolean
          saved: boolean
        }[]
      }
      replace_inventory_location_labels: {
        Args: { _inventory_location_id: string; _organization_id: string }
        Returns: Json
      }
      register_invoice_batch_segment: {
        Args: {
          _file_size: number
          _organization_id: string
          _segment_id: string
          _storage_path: string
        }
        Returns: Json
      }
      release_invoice_batch_segment: {
        Args: { _organization_id: string; _segment_id: string }
        Returns: Json
      }
      release_supply_request_commitment: {
        Args: { _organization_id: string; _request_id: string; _release_kind: string; _release_reason: string }
        Returns: Json
      }

      decide_supply_request: {
        Args: {
          _organization_id: string
          _request_id: string
          _decision: Database["public"]["Enums"]["supply_request_status"]
          _staff_visible_note?: string
          _internal_note?: string
          _expected_updated_at?: string
        }
        Returns: Json
      }
      list_staff_supply_request_updates: {
        Args: { _organization_id: string; _request_ids: string[] }
        Returns: {
          id: string
          supply_request_id: string
          status_from: Database["public"]["Enums"]["supply_request_status"] | null
          status_to: Database["public"]["Enums"]["supply_request_status"] | null
          staff_visible_note: string | null
          event_kind: string | null
          created_at: string
          compound_action: string | null
        }[]
      }
      accept_invitation: {
        Args: { _raw_token: string }
        Returns: {
          organization_id: string
          role: Database["public"]["Enums"]["org_role"]
          route: string
        }[]
      }
      adjust_inventory_location_quantity: {
        Args: {
          _adjustment_amount: number
          _inventory_item_id: string
          _inventory_location_id: string
          _organization_id: string
          _reason: string
        }
        Returns: Json
      }
      adjust_inventory_quantity: {
        Args: {
          _adjustment_amount: number
          _inventory_item_id: string
          _organization_id: string
          _reason: string
        }
        Returns: number
      }
      adopt_catalog_vendor_product: {
        Args: { _catalog_vendor_product_id: string; _organization_id: string }
        Returns: Json
      }
      get_organization_vendor_catalog_coverage: {
        Args: { _organization_id: string; _vendor_id: string }
        Returns: Json
      }
      link_organization_vendor_to_catalog_vendor: {
        Args: {
          _catalog_vendor_id: string
          _expected_updated_at: string
          _organization_id: string
          _vendor_id: string
        }
        Returns: Json
      }
      confirm_invoice_item_product: {
        Args: {
          _invoice_item_id: string
          _organization_id: string
          _product_id: string
          _remember_vendor_sku?: boolean
          _source_file_id: string
        }
        Returns: Json
      }
      confirm_invoice_item_product_expected: {
        Args: {
          _expected_product_id: string | null
          _invoice_item_id: string
          _organization_id: string
          _product_id: string
          _remember_vendor_sku?: boolean
          _source_file_id: string
        }
        Returns: Json
      }
      create_inventory_location:
        | {
            Args: { _description?: string; _name: string; _organization_id: string }
            Returns: string
          }
        | {
            Args: {
              _description: string | null
              _location_type: string
              _name: string
              _organization_id: string
              _parent_id: string | null
              _request_key: string
            }
            Returns: Json
          }
      create_invitation: {
        Args: {
          _default_location_id: string
          _default_team_id: string
          _invited_email: string
          _invited_name: string
          _invited_role: Database["public"]["Enums"]["org_role"]
          _organization_id: string
        }
        Returns: string
      }
      create_organization: { Args: { _name: string }; Returns: string }
      create_invoice_upload_batch: {
        Args: {
          _content_sha256: string
          _detector: string
          _file_size: number
          _organization_id: string
          _original_filename: string
          _page_count: number
          _segments: Json
          _storage_path: string
          _vendor_key: string
          _vendor_name: string
        }
        Returns: Json
      }
      create_product_from_invoice_item: {
        Args: {
          _invoice_item_id: string
          _organization_id: string
          _source_file_id: string
        }
        Returns: Json
      }
      delete_invoice_permanently: {
        Args: { _organization_id: string; _source_file_id: string }
        Returns: Json
      }
      fail_invoice_batch_segment: {
        Args: { _error: string; _organization_id: string; _segment_id: string }
        Returns: undefined
      }
      forget_invoice_vendor_signatures: {
        Args: { _organization_id: string; _source_file_id: string }
        Returns: number
      }
      get_catalog_vendor_product_admin_detail: {
        Args: { _catalog_vendor_product_id: string; _organization_id: string }
        Returns: Json
      }
      has_org_role: {
        Args: {
          _org: string
          _roles: Database["public"]["Enums"]["org_role"][]
          _user: string
        }
        Returns: boolean
      }
      is_org_admin: { Args: { _org: string; _user: string }; Returns: boolean }
      is_org_member: { Args: { _org: string; _user: string }; Returns: boolean }
      list_invoice_upload_batches: {
        Args: { _limit?: number; _organization_id: string }
        Returns: Json
      }
      list_organization_member_identities: {
        Args: { _organization_id: string }
        Returns: {
          default_location_name: string
          default_team_name: string
          display_name: string
          email: string
          user_id: string
        }[]
      }
      resolve_inventory_count_label: { Args: { _token: string }; Returns: Json }
      revoke_inventory_location_labels: {
        Args: { _inventory_location_id: string; _organization_id: string }
        Returns: number
      }
      save_staff_product: {
        Args: {
          _catalog_vendor_product_id?: string
          _inventory_item_id?: string
          _organization_id: string
          _product_id?: string
        }
        Returns: {
          created_at: string
          identity_key: string
          saved: boolean
        }[]
      }
      set_inventory_location_active: {
        Args: {
          _active: boolean
          _inventory_location_id: string
          _organization_id: string
        }
        Returns: undefined
      }
      submit_inventory_count:
        | {
            Args: {
              _idempotency_key: string
              _inventory_location_id: string
              _lines: Json
              _organization_id: string
            }
            Returns: Json
          }
        | {
            Args: {
              _idempotency_key: string
              _inventory_location_id: string
              _line_notes: Json
              _lines: Json
              _organization_id: string
            }
            Returns: Json
          }
      update_inventory_location_details: {
        Args: {
          _description: string | null
          _inventory_location_id: string
          _location_type: string
          _name: string
          _organization_id: string
        }
        Returns: Json
      }
      set_inventory_location_parent: {
        Args: {
          _inventory_location_id: string
          _organization_id: string
          _parent_id: string | null
        }
        Returns: Json
      }
      archive_inventory_location: {
        Args: {
          _destination_id: string | null
          _inventory_location_id: string
          _organization_id: string
          _request_key: string
        }
        Returns: Json
      }
      assign_inventory_location_items: {
        Args: {
          _inventory_item_ids: string[]
          _inventory_location_id: string
          _organization_id: string
        }
        Returns: Json
      }
      unassign_inventory_location_item: {
        Args: {
          _disable_rule: boolean
          _inventory_item_id: string
          _inventory_location_id: string
          _organization_id: string
        }
        Returns: Json
      }
      put_away_inventory_stock: {
        Args: {
          _inventory_item_id: string
          _organization_id: string
          _quantity: number
          _request_key: string
          _to_inventory_location_id: string
        }
        Returns: Json
      }
      list_inventory_location_tree: {
        Args: { _include_archived?: boolean; _organization_id: string }
        Returns: {
          active: boolean
          active_label_count: number
          archived_at: string | null
          assigned_count: number
          child_count: number
          depth: number
          id: string
          kind: string
          last_counted_at: string | null
          location_type: string
          name: string
          parent_id: string | null
          path: string
          stocked_count: number
          under_review_count: number
        }[]
      }
      get_inventory_location_home: {
        Args: {
          _inventory_location_id: string
          _organization_id: string
        }
        Returns: Json
      }
      search_inventory_stock: {
        Args: {
          _inventory_location_id?: string
          _limit?: number
          _offset?: number
          _organization_id: string
          _query?: string
          _unassigned_only?: boolean
        }
        Returns: Json[]
      }
      list_inventory_location_events: {
        Args: {
          _before?: string
          _inventory_location_id: string
          _limit?: number
          _organization_id: string
        }
        Returns: Json[]
      }
      request_inventory_item: {
        Args: {
          _details: string | null
          _inventory_location_id: string | null
          _organization_id: string
          _request_key: string
          _requested_name: string
        }
        Returns: Json
      }
      list_inventory_item_requests: {
        Args: {
          _before?: string
          _limit?: number
          _organization_id: string
          _status?: string
        }
        Returns: Json[]
      }
      resolve_inventory_item_request: {
        Args: {
          _add_to_location: boolean
          _inventory_item_id: string | null
          _note: string | null
          _organization_id: string
          _outcome: string
          _request_id: string
          _request_key: string
        }
        Returns: Json
      }
      approve_inventory_count_lines_as_additional: {
        Args: {
          _count_line_ids: string[]
          _exceptional: boolean
          _expected_versions?: Json
          _organization_id: string
          _reason: string
          _request_key: string
        }
        Returns: Json
      }
      reconcile_inventory_count_lines: {
        Args: {
          _exceptional: boolean
          _expected_versions: Json
          _gain_line_ids: string[]
          _loss_line_ids: string[]
          _organization_id: string
          _reason: string
          _request_key: string
        }
        Returns: Json
      }
      list_inventory_count_relocations: {
        Args: {
          _before?: string
          _limit?: number
          _organization_id: string
        }
        Returns: Json[]
      }
      list_inventory_additional_stock_approvals: {
        Args: {
          _before?: string
          _limit?: number
          _organization_id: string
        }
        Returns: Json[]
      }
      preview_inventory_count: {
        Args: {
          _inventory_location_id: string
          _lines: Json
          _organization_id: string
        }
        Returns: Json
      }
      list_inventory_count_review_queue: {
        Args: {
          _after_count_line_id?: string
          _after_submitted_at?: string
          _inventory_location_id?: string
          _limit?: number
          _organization_id: string
        }
        Returns: Json
      }
      get_inventory_count_review_summary: {
        Args: { _organization_id: string }
        Returns: Json
      }
      get_inventory_count_review_summaries: {
        Args: { _count_session_ids: string[]; _organization_id: string }
        Returns: Json
      }
      list_inventory_count_gain_checks: {
        Args: { _count_line_ids: string[]; _organization_id: string }
        Returns: Json[]
      }
      list_inventory_count_review_history: {
        Args: {
          _after_decided_at?: string
          _after_decision_id?: string
          _exceptional_only?: boolean
          _limit?: number
          _organization_id: string
        }
        Returns: Json
      }
      list_my_inventory_count_reviews: {
        Args: { _limit?: number; _organization_id: string }
        Returns: Json
      }
      decide_inventory_count_lines: {
        Args: {
          _count_line_ids: string[]
          _decision: string
          _exceptional: boolean
          _expected_versions?: Json
          _organization_id: string
          _reason: string
          _request_key: string
        }
        Returns: Json
      }
      update_inventory_location: {
        Args: {
          _description?: string
          _inventory_location_id: string
          _name: string
          _organization_id: string
        }
        Returns: undefined
      }
      update_organization_member: {
        Args: { _organization_id: string; _membership_id: string; _changes: Json }
        Returns: undefined
      }
      normalize_catalog_sku: { Args: { _value: string }; Returns: string }
      match_invoice_item_to_catalog_listing: {
        Args: {
          _catalog_vendor_product_id: string
          _expected_product_id: string | null
          _invoice_item_id: string
          _organization_id: string
          _source_file_id: string
        }
        Returns: Json
      }
      move_inventory_stock: {
        Args: {
          _from_inventory_location_id: string
          _idempotency_key: string
          _inventory_item_id: string
          _organization_id: string
          _quantity: number
          _source?: string
          _to_inventory_location_id: string
        }
        Returns: Json
      }
      normalize_catalog_sku_match_key: {
        Args: { _value: string }
        Returns: string
      }
      normalize_catalog_text: { Args: { _value: string }; Returns: string }
      persist_invoice_document_identity: {
        Args: {
          _document_type: string
          _order_date: string
          _order_number: string
          _organization_id: string
          _source_file_id: string
        }
        Returns: undefined
      }
      post_reviewed_invoice: {
        Args: { _organization_id: string; _source_file_id: string }
        Returns: Json
      }
      receive_invoice_inventory_item: {
        Args: {
          _category: string
          _name: string
          _organization_id: string
          _quantity: number
          _sku: string
          _unit: string
          _unit_price: number
          _vendor_name: string
        }
        Returns: {
          created: boolean
          inventory_item_id: string
        }[]
      }
      get_supply_request_product_specifications: {
        Args: {
          _catalog_vendor_product_ids: string[]
          _organization_id: string
        }
        Returns: {
          catalog_vendor_product_id: string
          specification: string
        }[]
      }
      rematch_invoice_vendor_products: {
        Args: { _organization_id: string; _source_file_id: string }
        Returns: number
      }
      resolve_invoice_exact_product_identities: {
        Args: { _organization_id: string; _source_file_id: string }
        Returns: Json
      }
      remember_invoice_vendor_signatures: {
        Args: {
          _evidence: Json
          _organization_id: string
          _source_file_id: string
          _vendor_id: string
        }
        Returns: number
      }
      revoke_invitation: { Args: { _id: string }; Returns: undefined }
      search_invoice_line_catalog_listings: {
        Args: {
          _limit?: number
          _organization_id: string
          _query: string
          _source_file_id: string
        }
        Returns: Json
      }
      search_supply_request_products: {
        Args: {
          _limit?: number
          _organization_id: string
          _query: string
        }
        Returns: {
          catalog_vendor_product_id: string
          identity_source: string
          inventory_item_id: string
          manufacturer: string
          package_display: string
          package_status: string
          product_id: string
          product_name: string
          result_key: string
          vendor_name: string
          vendor_product_id: string
          vendor_sku: string
        }[]
      }
      search_supply_request_products_with_signals: {
        Args: {
          _limit?: number
          _organization_id: string
          _query: string
        }
        Returns: {
          catalog_vendor_product_id: string
          identity_source: string
          inventory_item_id: string
          manufacturer: string
          package_display: string
          package_status: string
          product_id: string
          product_name: string
          result_key: string
          vendor_name: string
          vendor_product_id: string
          vendor_sku: string
          variant_detail: string
          unit: string
          pack_size: string
          is_saved: boolean
          approved_request_count: number
          last_approved_at: string
          purchase_count: number
          last_purchased_at: string
          match_tier: number
        }[]
      }
      list_requestable_certification_types: {
        Args: { _organization_id: string }
        Returns: {
          code: string
          description: string
          issuing_body: string
          name: string
        }[]
      }
      list_requestable_concept_products: {
        Args: {
          _certification_codes?: string[]
          _concept_id: string
          _limit?: number
          _organization_id: string
        }
        Returns: {
          approved_request_count: number
          attributes: Json
          availability: string
          brand_name: string
          catalog_concept_id: string
          catalog_product_id: string
          catalog_vendor_product_id: string
          certification_codes: string[]
          concepts: Json
          display_name: string
          eligible_listing_count: number
          group_key: string
          identity_source: string
          inventory_item_id: string
          is_saved: boolean
          last_approved_at: string
          last_purchased_at: string
          manufacturer: string
          match_tier: number
          member_product_count: number
          pack_size: string
          package_display: string
          package_status: string
          product_id: string
          purchase_count: number
          purchase_restriction: string
          rank: number
          reference_code: string
          result_key: string
          result_type: string
          unit: string
          variant_detail: string
          vendor_name: string
          vendor_product_id: string
        }[]
      }
      resolve_request_line_catalog_identities: {
        Args: {
          _catalog_product_ids?: string[]
          _concept_ids?: string[]
          _organization_id: string
        }
        Returns: {
          attributes: Json
          availability: string
          brand_name: string
          certification_codes: string[]
          concepts: Json
          display_name: string
          id: string
          identity_type: string
          manufacturer: string
          member_product_count: number
        }[]
      }
      search_requestable_products: {
        Args: {
          _certification_codes?: string[]
          _limit?: number
          _organization_id: string
          _query: string
        }
        Returns: {
          approved_request_count: number
          attributes: Json
          availability: string
          brand_name: string
          catalog_concept_id: string
          catalog_product_id: string
          catalog_vendor_product_id: string
          certification_codes: string[]
          concepts: Json
          display_name: string
          eligible_listing_count: number
          group_key: string
          identity_source: string
          inventory_item_id: string
          is_saved: boolean
          last_approved_at: string
          last_purchased_at: string
          manufacturer: string
          match_tier: number
          member_product_count: number
          pack_size: string
          package_display: string
          package_status: string
          product_id: string
          purchase_count: number
          purchase_restriction: string
          rank: number
          reference_code: string
          result_key: string
          result_type: string
          unit: string
          variant_detail: string
          vendor_name: string
          vendor_product_id: string
        }[]
      }
      seed_product_categories: {
        Args: { _organization_id: string }
        Returns: undefined
      }
      seed_structured_invoice_draft: {
        Args: {
          _extraction: Json
          _organization_id: string
          _provider: string
          _source_file_id: string
        }
        Returns: boolean
      }
      set_inventory_count_policy: {
        Args: {
          _enabled: boolean
          _interval_days: number
          _organization_id: string
        }
        Returns: Json
      }
      set_inventory_replenishment_rule: {
        Args: {
          _expected_updated_at?: string
          _inventory_item_id: string
          _inventory_location_id: string
          _minimum_quantity: number
          _organization_id: string
          _target_quantity: number
        }
        Returns: Json
      }
      set_inventory_replenishment_rule_enabled: {
        Args: {
          _enabled: boolean
          _expected_updated_at: string
          _organization_id: string
          _rule_id: string
        }
        Returns: Json
      }
      stock_catalog_vendor_product: {
        Args: {
          _catalog_vendor_product_id: string
          _organization_id: string
          _par_level?: number
          _unit?: string
        }
        Returns: Json
      }
      submit_supply_request: {
        Args: {
          _items: Json
          _location_id: string
          _notes: string
          _organization_id: string
          _request_type: Database["public"]["Enums"]["supply_request_type"]
          _team_id: string
        }
        Returns: string
      }
      update_submitted_supply_request: {
        Args: {
          _items: Json
          _location_id: string
          _notes: string
          _organization_id: string
          _request_id: string
          _request_type: Database["public"]["Enums"]["supply_request_type"]
          _team_id: string
        }
        Returns: Json
      }
      transition_supply_request: {
        Args: {
          _internal_note?: string
          _organization_id: string
          _request_id: string
          _staff_visible_note?: string
          _status: Database["public"]["Enums"]["supply_request_status"]
        }
        Returns: Json
      }
      unlink_invoice_item_product: {
        Args: {
          _forget_mapping?: boolean
          _invoice_item_id: string
          _organization_id: string
          _source_file_id: string
        }
        Returns: undefined
      }
    }
    Enums: {
      org_role: "owner" | "admin" | "staff"
      supply_request_status:
        | "submitted"
        | "under_review"
        | "approved"
        | "ordered"
        | "received"
        | "completed"
        | "denied"
        | "cancelled"
      supply_request_type: "reorder" | "low_stock" | "out_of_stock" | "new_item"
    }
    CompositeTypes: {
      [_ in never]: never
    }
  }
}

type DatabaseWithoutInternals = Omit<Database, "__InternalSupabase">

type DefaultSchema = DatabaseWithoutInternals[Extract<keyof Database, "public">]

export type Tables<
  DefaultSchemaTableNameOrOptions extends
    | keyof (DefaultSchema["Tables"] & DefaultSchema["Views"])
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof (DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
        DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Views"])
    : never = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? (DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
      DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Views"])[TableName] extends {
      Row: infer R
    }
    ? R
    : never
  : DefaultSchemaTableNameOrOptions extends keyof (DefaultSchema["Tables"] &
        DefaultSchema["Views"])
    ? (DefaultSchema["Tables"] &
        DefaultSchema["Views"])[DefaultSchemaTableNameOrOptions] extends {
        Row: infer R
      }
      ? R
      : never
    : never

export type TablesInsert<
  DefaultSchemaTableNameOrOptions extends
    | keyof DefaultSchema["Tables"]
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"][TableName] extends {
      Insert: infer I
    }
    ? I
    : never
  : DefaultSchemaTableNameOrOptions extends keyof DefaultSchema["Tables"]
    ? DefaultSchema["Tables"][DefaultSchemaTableNameOrOptions] extends {
        Insert: infer I
      }
      ? I
      : never
    : never

export type TablesUpdate<
  DefaultSchemaTableNameOrOptions extends
    | keyof DefaultSchema["Tables"]
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"][TableName] extends {
      Update: infer U
    }
    ? U
    : never
  : DefaultSchemaTableNameOrOptions extends keyof DefaultSchema["Tables"]
    ? DefaultSchema["Tables"][DefaultSchemaTableNameOrOptions] extends {
        Update: infer U
      }
      ? U
      : never
    : never

export type Enums<
  DefaultSchemaEnumNameOrOptions extends
    | keyof DefaultSchema["Enums"]
    | { schema: keyof DatabaseWithoutInternals },
  EnumName extends DefaultSchemaEnumNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"]
    : never = never,
> = DefaultSchemaEnumNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"][EnumName]
  : DefaultSchemaEnumNameOrOptions extends keyof DefaultSchema["Enums"]
    ? DefaultSchema["Enums"][DefaultSchemaEnumNameOrOptions]
    : never

export type CompositeTypes<
  PublicCompositeTypeNameOrOptions extends
    | keyof DefaultSchema["CompositeTypes"]
    | { schema: keyof DatabaseWithoutInternals },
  CompositeTypeName extends PublicCompositeTypeNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"]
    : never = never,
> = PublicCompositeTypeNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"][CompositeTypeName]
  : PublicCompositeTypeNameOrOptions extends keyof DefaultSchema["CompositeTypes"]
    ? DefaultSchema["CompositeTypes"][PublicCompositeTypeNameOrOptions]
    : never

export const Constants = {
  public: {
    Enums: {
      org_role: ["owner", "admin", "staff"],
      supply_request_status: [
        "submitted",
        "under_review",
        "approved",
        "ordered",
        "received",
        "completed",
        "denied",
        "cancelled",
      ],
      supply_request_type: ["reorder", "low_stock", "out_of_stock", "new_item"],
    },
  },
} as const
