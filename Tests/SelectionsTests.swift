import CoreGraphics
import Foundation
import PDFKit

func selectionTests(project: Project, comparison: FinishComparison, labels: [String], images: [CGImage], name: String)
    throws
{
    for prices in [false, true] {
        let review = Selections(project: project, labels: labels, quote: comparison, costs: prices)
        let data = try review.pdf(images: images)
        guard let book = PDFDocument(data: data) else { throw CADFailure("Unreadable selections PDF") }
        try check(book.pageCount == 1 + (comparison.lines.count + 12) / 13, "Schedule pagination")
        let text = book.string ?? ""
        try check(text.contains(project.name) && text.contains("Preferred option"), "Missing design review header")
        if prices {
            try check(
                text.contains("USD") && text.contains("Rate") && text.contains("Example"), "Missing price disclosure")
        } else {
            try check(
                !text.contains("$") && !text.contains("USD") && !text.contains("Rate") && !text.contains("Example"),
                "Money or price provenance leaked into a design-only report")
        }
        try data.write(to: URL(fileURLWithPath: ".build/\(name) " + (prices ? "Selections" : "Design") + ".pdf"))
    }
}
