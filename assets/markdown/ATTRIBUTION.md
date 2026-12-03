Markdown rendering uses Marked 18.2.0 (MIT), DOMPurify 3.4.17 (Apache-2.0 or MPL-2.0), and Mermaid 10.9.3 (MIT).

Chat math rendering uses KaTeX 0.19.1 (MIT), with MathML output rendered by WebKit.
See LICENSE-katex-renderer. Upstream: https://katex.org/
The npm package integrity is SHA-512:
`jG8uKntjSEcm2EpQOh0XturpPuuC9r3Sq5HLHdsFdWZT27E672SF19QEi+of0/YeOy15lDgRhKvr5614uRrEfA==`.
No math fonts, stylesheets or scripts are loaded from the network.

Page export uses Turndown 7.2.5 and turndown-plugin-gfm 1.0.2 (MIT).
See LICENSE-turndown and LICENSE-turndown-plugin-gfm.
Upstream: https://github.com/mixmark-io/turndown and https://github.com/mixmark-io/turndown-plugin-gfm

Packages were retrieved from the npm registry and checked against their SHA-512 integrity values. The application bundles these libraries locally and does not load scripts from a CDN. Original licenses are included in this directory.

Upstream: https://marked.js.org/ and https://github.com/cure53/DOMPurify

Mermaid 10.9.3 is licensed under MIT; see LICENSE-mermaid.
Upstream: https://github.com/mermaid-js/mermaid/tree/mermaid%4010.9.3

The bundled mermaid.js also contains third-party code. Components identified
in the bundle include:

- DOMPurify 3.1.6: Apache-2.0 or MPL-2.0; see LICENSE-dompurify.
- js-yaml 4.1.0: MIT; see LICENSE-js-yaml.
- KaTeX 0.16.11: MIT; see LICENSE-katex.

This is not a complete inventory of the bundled dependencies. Their original
licenses and copyright notices continue to apply.
