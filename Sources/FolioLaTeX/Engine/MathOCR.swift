public import AppKit
import Vision

/// "Equation from screenshot": on-device Vision text recognition, then Unicode math turned
/// into LaTeX (² → ^{2}, α → \alpha, √ → \sqrt, ≤ → \leq…).
///
/// Vision reads text, not layout, so stacked fractions and matrices come back flat. The result
/// opens in the equation editor with a live preview for checking, never straight into the file.
public nonisolated enum MathOCR {
    public static func recognize(_ image: NSImage) async throws -> String {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return "" }
        let lines: [String] = try await withCheckedThrowingContinuation { continuation in
            let request = VNRecognizeTextRequest { request, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let observations = (request.results as? [VNRecognizedTextObservation]) ?? []
                // Top to bottom.
                let sorted = observations.sorted { $0.boundingBox.midY > $1.boundingBox.midY }
                continuation.resume(returning: sorted.compactMap { $0.topCandidates(1).first?.string })
            }
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            do {
                try VNImageRequestHandler(cgImage: cg).perform([request])
            } catch {
                continuation.resume(throwing: error)
            }
        }
        return latex(from: lines.joined(separator: " \\\\ "))
    }

    static let symbols: [Character: String] = [
        "α": "\\alpha", "β": "\\beta", "γ": "\\gamma", "δ": "\\delta", "ε": "\\varepsilon", "ϵ": "\\epsilon", "ζ": "\\zeta",
        "η": "\\eta", "θ": "\\theta", "κ": "\\kappa", "λ": "\\lambda", "μ": "\\mu", "ν": "\\nu", "ξ": "\\xi", "π": "\\pi",
        "ρ": "\\rho", "σ": "\\sigma", "τ": "\\tau", "φ": "\\varphi", "ϕ": "\\phi", "χ": "\\chi", "ψ": "\\psi", "ω": "\\omega",
        "Γ": "\\Gamma", "Δ": "\\Delta", "Θ": "\\Theta", "Λ": "\\Lambda", "Π": "\\Pi", "Σ": "\\Sigma", "Φ": "\\Phi", "Ψ": "\\Psi",
        "Ω": "\\Omega", "∑": "\\sum", "∏": "\\prod", "∫": "\\int", "∮": "\\oint", "∞": "\\infty", "∂": "\\partial", "∇": "\\nabla",
        "≤": "\\leq", "≥": "\\geq", "≠": "\\neq", "≈": "\\approx", "≡": "\\equiv", "∼": "\\sim", "∝": "\\propto", "±": "\\pm",
        "∓": "\\mp", "×": "\\times", "÷": "\\div", "·": "\\cdot", "⋅": "\\cdot", "∈": "\\in", "∉": "\\notin", "⊂": "\\subset",
        "⊆": "\\subseteq", "∪": "\\cup", "∩": "\\cap", "∅": "\\emptyset", "∀": "\\forall", "∃": "\\exists", "→": "\\to",
        "←": "\\leftarrow", "⇒": "\\Rightarrow", "⇔": "\\Leftrightarrow", "↦": "\\mapsto", "ℝ": "\\mathbb{R}", "ℕ": "\\mathbb{N}",
        "ℤ": "\\mathbb{Z}", "ℚ": "\\mathbb{Q}", "ℂ": "\\mathbb{C}", "…": "\\ldots", "−": "-", "′": "'",
    ]
    static let superscripts: [Character: Character] = [
        "⁰": "0", "¹": "1", "²": "2", "³": "3", "⁴": "4", "⁵": "5", "⁶": "6", "⁷": "7", "⁸": "8", "⁹": "9", "⁺": "+", "⁻": "-",
        "ⁿ": "n", "ⁱ": "i", "⁽": "(", "⁾": ")",
    ]
    static let subscripts: [Character: Character] = [
        "₀": "0", "₁": "1", "₂": "2", "₃": "3", "₄": "4", "₅": "5", "₆": "6", "₇": "7", "₈": "8", "₉": "9", "₊": "+", "₋": "-",
        "ₙ": "n", "ᵢ": "i", "ⱼ": "j", "ₓ": "x", "₍": "(", "₎": ")",
    ]

    /// Unicode math → LaTeX. `√x` and `√(a+b)` become `\sqrt{…}`; runs of super/subscript
    /// characters become one `^{…}` / `_{…}`.
    public static func latex(from text: String) -> String {
        var out = ""
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if superscripts[c] != nil || subscripts[c] != nil {
                let table = superscripts[c] != nil ? superscripts : subscripts
                var run = ""
                while i < chars.count, let mapped = table[chars[i]] {
                    run.append(mapped)
                    i += 1
                }
                out += (table == superscripts ? "^" : "_") + (run.count == 1 ? run : "{\(run)}")
                continue
            }
            if c == "√" {
                i += 1
                var body = ""
                if i < chars.count, chars[i] == "(" {
                    var depth = 0
                    i += 1
                    while i < chars.count, !(chars[i] == ")" && depth == 0) {
                        if chars[i] == "(" { depth += 1 }
                        if chars[i] == ")" { depth -= 1 }
                        body.append(chars[i])
                        i += 1
                    }
                    i += 1
                } else {
                    while i < chars.count, chars[i].isLetter || chars[i].isNumber {
                        body.append(chars[i])
                        i += 1
                    }
                }
                out += "\\sqrt{\(latex(from: body))}"
                continue
            }
            if let command = symbols[c] {
                out += command
                // Keep commands from running into the next letter: \alpha x, not \alphax.
                if command.last?.isLetter == true, i + 1 < chars.count, chars[i + 1].isLetter { out += " " }
            } else {
                out.append(c)
            }
            i += 1
        }
        return out.trimmingCharacters(in: .whitespaces)
    }
}
