import SwiftUI

struct CaptureEvidenceDisclosure: View {
    let draft: TransactionDraft

    var body: some View {
        let review = CaptureEvidenceReview.make(from: draft)
        if !review.isEmpty {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    ForEach(review.fields) { field in
                        fieldRow(field)
                    }
                    if !review.generalEvidence.isEmpty {
                        generalRow(review.generalEvidence)
                    }
                }
                .padding(.top, Theme.Spacing.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                HStack(spacing: Theme.Spacing.xs) {
                    Image(systemName: "text.magnifyingglass")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("依据/来源")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .frame(minHeight: 32, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("依据与来源")
                .accessibilityHint("展开查看各字段的来源、原文、置信度、候选和错误")
            }
            .tint(.secondary)
        }
    }

    private func fieldRow(_ item: CaptureEvidenceReview.Field) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(fieldHeader(item))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(Array(item.evidence.enumerated()), id: \.offset) { _, evidence in
                evidenceBlock(evidence, fieldSource: item.source)
            }

            if !item.candidates.isEmpty {
                Text("候选：\(item.candidates.map(\.name).joined(separator: "、"))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let failureCode = item.failureCode {
                Text("错误：\(failureCode.evidenceDescription)")
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.accessibilityDescription)
    }

    private func generalRow(_ evidence: [CaptureEvidence]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("通用依据")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
            ForEach(Array(evidence.enumerated()), id: \.offset) { _, item in
                evidenceBlock(item, fieldSource: nil)
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "通用依据；" + evidence.map(\.accessibilityDescription).joined(separator: "；")
        )
    }

    @ViewBuilder
    private func evidenceBlock(
        _ evidence: CaptureEvidence,
        fieldSource: FieldSource?
    ) -> some View {
        let metadata = evidenceMetadata(evidence, fieldSource: fieldSource)
        if !metadata.isEmpty || evidence.rawText != nil || evidence.locator != nil {
            VStack(alignment: .leading, spacing: 3) {
                if !metadata.isEmpty {
                    Text(metadata.joined(separator: " · "))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let rawText = evidence.rawText {
                    Text("原文：\(rawText)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let locator = evidence.locator {
                    Text(locator.evidenceDescription)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func fieldHeader(_ item: CaptureEvidenceReview.Field) -> String {
        if item.status == .resolved {
            return "\(item.field.evidenceDisplayName) · \(item.source.evidenceDisplayName)"
        }
        return "\(item.field.evidenceDisplayName) · \(item.source.evidenceDisplayName) · \(item.status.evidenceDisplayName)"
    }

    private func evidenceMetadata(
        _ evidence: CaptureEvidence,
        fieldSource: FieldSource?
    ) -> [String] {
        var parts: [String] = []
        if fieldSource != evidence.source {
            parts.append("来源：\(evidence.source.evidenceDisplayName)")
        }
        if let captureSource = evidence.captureSource {
            parts.append("\(captureSource.evidenceDisplayName)捕获")
        }
        if let confidenceText = evidence.confidenceText {
            parts.append("置信度 \(confidenceText)")
        }
        return parts
    }
}
