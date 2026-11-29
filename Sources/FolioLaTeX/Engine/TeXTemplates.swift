public import Foundation

/// Starting points for new documents. Each compiles with plain pdfLaTeX or Tectonic and uses
/// only packages every TeX distribution has.
public nonisolated enum TeXTemplate: String, CaseIterable, Identifiable, Sendable {
    case article, report, thesis, beamer, letter, cv, homework

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .article: "Article"
        case .report: "Report"
        case .thesis: "Thesis"
        case .beamer: "Slides"
        case .letter: "Letter"
        case .cv: "CV"
        case .homework: "Homework"
        }
    }

    public var subtitle: String {
        switch self {
        case .article: "Paper with abstract and references"
        case .report: "Chapters and a table of contents"
        case .thesis: "Front matter, chapters, appendix"
        case .beamer: "Beamer presentation"
        case .letter: "Formal letter"
        case .cv: "One-page résumé"
        case .homework: "Numbered problems and solutions"
        }
    }

    public var symbol: String {
        switch self {
        case .article: "doc.text"
        case .report: "book.closed"
        case .thesis: "graduationcap"
        case .beamer: "rectangle.on.rectangle"
        case .letter: "envelope"
        case .cv: "person.text.rectangle"
        case .homework: "pencil.and.list.clipboard"
        }
    }

    public var source: String {
        switch self {
        case .article:
            #"""
            \documentclass[11pt]{article}
            \usepackage[margin=1in]{geometry}
            \usepackage{amsmath, amssymb}
            \usepackage{graphicx}
            \usepackage{booktabs}
            \usepackage{hyperref}

            \title{Title of the Paper}
            \author{Your Name}
            \date{\today}

            \begin{document}
            \maketitle

            \begin{abstract}
            One paragraph on what you did, how, and what you found.
            \end{abstract}

            \section{Introduction}\label{sec:intro}
            State the problem and why it matters. Equation~\eqref{eq:energy} is the classic example.
            \begin{equation}
              E = mc^2 \label{eq:energy}
            \end{equation}

            \section{Method}\label{sec:method}
            Describe the approach.

            \section{Results}\label{sec:results}
            \begin{table}[htbp]
              \centering
              \caption{Results}\label{tab:results}
              \begin{tabular}{lr}
                \toprule
                Condition & Score \\
                \midrule
                Baseline & 0.71 \\
                Ours & 0.84 \\
                \bottomrule
              \end{tabular}
            \end{table}

            \section{Conclusion}
            Summarize what you found.

            \end{document}

            """#
        case .report:
            #"""
            \documentclass[11pt]{report}
            \usepackage[margin=1in]{geometry}
            \usepackage{amsmath}
            \usepackage{graphicx}
            \usepackage{hyperref}

            \title{Report Title}
            \author{Your Name}
            \date{\today}

            \begin{document}
            \maketitle
            \tableofcontents

            \chapter{Introduction}\label{ch:intro}
            What this report covers.

            \section{Background}
            Context the reader needs.

            \chapter{Findings}\label{ch:findings}
            What you found.

            \chapter{Recommendations}
            What should happen next.

            \end{document}

            """#
        case .thesis:
            #"""
            \documentclass[12pt, oneside]{book}
            \usepackage[margin=1.25in]{geometry}
            \usepackage{amsmath, amssymb, amsthm}
            \usepackage{graphicx}
            \usepackage{booktabs}
            \usepackage{setspace}
            \usepackage{hyperref}
            \onehalfspacing

            \newtheorem{theorem}{Theorem}[chapter]

            \begin{document}

            \frontmatter
            \begin{titlepage}
              \centering
              \vspace*{2in}
              {\LARGE Title of the Thesis\par}
              \vspace{1in}
              {\large Your Name\par}
              \vfill
              A thesis submitted for the degree of Doctor of Philosophy\par
              University Name, \the\year
            \end{titlepage}

            \chapter{Abstract}
            A one-page summary of the thesis.

            \tableofcontents

            \mainmatter
            \chapter{Introduction}\label{ch:intro}
            The question, why it matters, and how the thesis answers it.

            \chapter{Literature Review}\label{ch:review}
            What is already known.

            \chapter{Methods}\label{ch:methods}
            \begin{theorem}\label{thm:main}
              State the main result here.
            \end{theorem}

            \chapter{Conclusion}
            What the thesis contributes and what comes next.

            \appendix
            \chapter{Supplementary Material}

            \backmatter
            \end{document}

            """#
        case .beamer:
            #"""
            \documentclass{beamer}
            \usetheme{default}
            \setbeamertemplate{navigation symbols}{}

            \title{Presentation Title}
            \author{Your Name}
            \date{\today}

            \begin{document}

            \begin{frame}
              \titlepage
            \end{frame}

            \begin{frame}{Outline}
              \tableofcontents
            \end{frame}

            \section{Motivation}
            \begin{frame}{Why this matters}
              \begin{itemize}
                \item The problem
                \item Who has it
                \item What it costs
              \end{itemize}
            \end{frame}

            \section{Approach}
            \begin{frame}{The idea}
              \[ f(x) = \sum_{n=0}^{\infty} \frac{f^{(n)}(a)}{n!}(x-a)^n \]
            \end{frame}

            \begin{frame}{Takeaways}
              One sentence the audience should remember.
            \end{frame}

            \end{document}

            """#
        case .letter:
            #"""
            \documentclass[11pt]{letter}
            \usepackage[margin=1in]{geometry}

            \signature{Your Name}
            \address{Your Street \\ City, Postcode}

            \begin{document}
            \begin{letter}{Recipient Name \\ Their Organization \\ Street \\ City, Postcode}

            \opening{Dear Recipient Name,}

            The first paragraph says why you are writing.

            The second gives the details.

            \closing{Sincerely,}

            \end{letter}
            \end{document}

            """#
        case .cv:
            #"""
            \documentclass[10pt]{article}
            \usepackage[margin=0.75in]{geometry}
            \usepackage{enumitem}
            \usepackage[hidelinks]{hyperref}
            \setlist{nosep, leftmargin=*}
            \pagestyle{empty}
            \setlength{\parindent}{0pt}

            \newcommand{\entry}[3]{\textbf{#1} \hfill #2 \\ \textit{#3}\par\smallskip}
            \newcommand{\heading}[1]{\medskip{\large\textsc{#1}}\par\smallskip\hrule\medskip}

            \begin{document}

            {\LARGE Your Name}\par
            \smallskip
            City \quad \href{mailto:you@example.com}{you@example.com} \quad \url{https://example.com}

            \heading{Experience}
            \entry{Job Title, Company}{2023 -- now}{City}
            \begin{itemize}
              \item What you did, and the result, in one line.
            \end{itemize}

            \heading{Education}
            \entry{Degree, University}{2019 -- 2023}{City}

            \heading{Skills}
            Languages, tools and methods you use well.

            \end{document}

            """#
        case .homework:
            #"""
            \documentclass[11pt]{article}
            \usepackage[margin=1in]{geometry}
            \usepackage{amsmath, amssymb, amsthm}
            \usepackage{enumitem}

            \newtheorem*{solution}{Solution}
            \newcounter{problem}
            \newcommand{\problem}{\stepcounter{problem}\section*{Problem \theproblem}}

            \title{Course Name --- Homework 1}
            \author{Your Name}
            \date{Due \today}

            \begin{document}
            \maketitle

            \problem
            Show that $\sum_{k=1}^{n} k = \frac{n(n+1)}{2}$.

            \begin{proof}
            By induction on $n$. For $n = 1$ both sides equal $1$. Assume it holds for $n$; then
            \[ \sum_{k=1}^{n+1} k = \frac{n(n+1)}{2} + (n+1) = \frac{(n+1)(n+2)}{2}. \]
            \end{proof}

            \problem
            \begin{enumerate}[label=(\alph*)]
              \item First part.
              \item Second part.
            \end{enumerate}

            \end{document}

            """#
        }
    }
}
