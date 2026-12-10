import { readFile } from "node:fs/promises";
import { join } from "node:path";
// pdf.js constructs a DOMMatrix at import time for its canvas painter.
// This checker only builds operator lists, so that matrix is never used.
globalThis.DOMMatrix ??= class OperatorListDOMMatrix {};
const { AnnotationMode, getDocument, OPS } = await import("pdfjs-dist/legacy/build/pdf.mjs");

const directory = process.argv[2];
const samples = JSON.parse(await readFile(join(directory, "manifest.json"), "utf8"));

const paintOps = new Set([
    OPS.constructPath, OPS.stroke, OPS.fill, OPS.eoFill, OPS.fillStroke,
    OPS.eoFillStroke, OPS.closeStroke, OPS.closeFillStroke, OPS.closeEOFillStroke,
    OPS.showText,
]);

async function check(sample) {
    const result = { open: false, draw: false, subtype: false, contents: false, rect: false };
    const task = getDocument({
        data: new Uint8Array(await readFile(join(directory, sample.pdf))),
        stopAtErrors: true,
        useSystemFonts: false,
        isEvalSupported: false,
    });
    try {
        const doc = await task.promise;
        const page = await doc.getPage(sample.page);
        result.open = true;
        const annotations = await page.getAnnotations({ intent: "display" });
        const [annotation] = annotations;
        result.subtype = annotations.length === 1 && annotation.subtype === sample.subtype;
        result.contents = annotation?.contentsObj?.str === sample.contents;
        result.rect = annotation?.rect?.length === 4 &&
            annotation.rect.every((value, index) => Math.abs(value - sample.rect[index]) < 0.01);
        const { fnArray, argsArray } = await page.getOperatorList({
            intent: "display",
            annotationMode: AnnotationMode.ENABLE,
        });
        // Only count operations inside the annotation's appearance. The page
        // body is itself a text XObject and can also emit showText.
        let inAppearance = false;
        for (const [index, op] of fnArray.entries()) {
            if (op === OPS.beginAnnotation) {
                inAppearance = argsArray[index][0] === annotation?.id;
            } else if (op === OPS.endAnnotation) {
                inAppearance = false;
            } else if (inAppearance && (sample.freetext ? op === OPS.showText : paintOps.has(op))) {
                result.draw = true;
            }
        }
    } catch (error) {
        result.error = String(error);
    } finally {
        await task.destroy();
    }
    return result;
}

const results = {};
for (const sample of samples) {
    results[sample.sample] = await check(sample);
}
console.log("COMPAT_JSON " + JSON.stringify(results));

