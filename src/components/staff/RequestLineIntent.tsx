// Phase 7F.2: how flexible a saved request line is, for requesters and reviewers alike.
// Labels: Exact product, Vendor may vary, Alternatives allowed, Any approved product, plus
// required certifications. Legacy lines (no stored policy) show nothing new. Never a price.
import { IntentSummary } from "@/components/staff/RequesterDiscovery";
import { CERTIFICATION_RECHECK_NOTE } from "@/supply-requests/request-intent";
import type { SupplyRequestItemViewModel } from "@/supply-requests/staff-dashboard";

export function RequestLineIntent({ item }: { item: SupplyRequestItemViewModel }) {
  const names = new Map((item.requiredCertifications ?? []).map((cert) => [cert.code, cert.name]));
  const required = item.requiredCertificationCodes ?? [];
  if (!item.substitutionPolicy && required.length === 0) return null;
  return (
    <span className="block">
      <IntentSummary
        policy={item.substitutionPolicy}
        conceptName={item.conceptName}
        requiredCertificationCodes={required}
        names={names}
      />
      {item.substitutionPolicy === "concept_only" && (
        <span className="mt-1 block text-xs leading-5 text-[#697687]">
          No product chosen: any approved product from this group may be selected.
        </span>
      )}
      {required.length > 0 && (
        <span className="mt-1 block text-xs leading-5 text-[#697687]">
          {CERTIFICATION_RECHECK_NOTE}
        </span>
      )}
    </span>
  );
}
