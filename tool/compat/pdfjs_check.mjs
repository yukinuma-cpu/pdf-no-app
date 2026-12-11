import { readFile } from "node:fs/promises";
import { join } from "node:path";
// pdf.js constructs a DOMMatrix at import time for its canvas painter.
// This checker only builds operator lists, so that matrix is never used.
globalThis.DOMMatrix ??= class OperatorListDOMMatrix {};
const { AnnotationMode, getDocument, OPS } = await import("pdfjs-dist/legacy/build/pdf.mjs");

const paintOps = new Set([
    OPS.constructPath, OPS.stroke, OPS.fill, OPS.eoFill, OPS.fillStroke,
    OPS.eoFillStroke, OPS.closeStroke, OPS.closeFillStroke, OPS.closeEOFillStroke,
    OPS.showText,
]);
const strokeOps = new Set([OPS.stroke, OPS.closeStroke]);
const fillOps = new Set([OPS.fill, OPS.eoFill]);
const fillStrokeOps = new Set([
    OPS.fillStroke, OPS.eoFillStroke, OPS.closeFillStroke, OPS.closeEOFillStroke,
]);

function rectMatches(actual, expected) {
    return Array.isArray(actual) && actual.length === 4 &&
        actual.every((value, index) => Math.abs(value - expected[index]) < 0.01);
}

function normalizeScalar(value) {
    if (value == null) {
        return null;
    }
    return String(value).replace(/\r\n|\r/g, "\n");
}

function valuesMatch(actual, expected) {
    if (Array.isArray(expected)) {
        const list = Array.isArray(actual)
            ? actual
            : (actual == null || actual === "" ? [] : [actual]);
        return list.length === expected.length &&
            list.every((value, index) => normalizeScalar(value) === normalizeScalar(expected[index]));
    }
    const candidate = Array.isArray(actual)
        ? (actual.length === 1 ? actual[0] : null)
        : actual;
    return normalizeScalar(candidate) === normalizeScalar(expected);
}

function lookupFieldGroup(fieldObjects, name) {
    if (!fieldObjects) {
        return null;
    }
    if (fieldObjects instanceof Map) {
        return fieldObjects.get(name) ?? null;
    }
    return Object.prototype.hasOwnProperty.call(fieldObjects, name) ? fieldObjects[name] : null;
}

function recordPaint(stats, op, args) {
    if (op === OPS.showText || op === OPS.showSpacedText) {
        stats.showText += 1;
        return;
    }
    const paintOp = op === OPS.constructPath && typeof args?.[0] === "number" ? args[0] : op;
    if (strokeOps.has(paintOp)) {
        stats.stroke += 1;
    } else if (fillOps.has(paintOp)) {
        stats.fill += 1;
    } else if (fillStrokeOps.has(paintOp)) {
        stats.stroke += 1;
        stats.fill += 1;
    }
}

async function checkAnnotation(directory, sample) {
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
        result.rect = rectMatches(annotation?.rect, sample.rect);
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
            } else if (inAppearance && (sample.appearance_text ? op === OPS.showText : paintOps.has(op))) {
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

async function checkForms(directory, manifestFile) {
    const manifest = JSON.parse(await readFile(join(directory, manifestFile), "utf8"));
    const results = {};
    const task = getDocument({
        data: new Uint8Array(await readFile(join(directory, manifest.pdf))),
        stopAtErrors: true,
        useSystemFonts: false,
        isEvalSupported: false,
    });
    try {
        const doc = await task.promise;
        const fieldObjects = await doc.getFieldObjects();
        const pageCache = new Map();
        for (const entry of manifest.fields) {
            if (!pageCache.has(entry.page)) {
                const page = await doc.getPage(entry.page);
                const annotations = await page.getAnnotations({ intent: "display" });
                const { fnArray, argsArray } = await page.getOperatorList({
                    intent: "display",
                    annotationMode: AnnotationMode.ENABLE,
                });
                const statsById = new Map();
                let activeId = null;
                for (const [index, op] of fnArray.entries()) {
                    if (op === OPS.beginAnnotation) {
                        activeId = argsArray[index]?.[0] ?? null;
                        if (activeId !== null && !statsById.has(activeId)) {
                            statsById.set(activeId, { showText: 0, stroke: 0, fill: 0 });
                        }
                    } else if (op === OPS.endAnnotation) {
                        activeId = null;
                    } else if (activeId !== null) {
                        recordPaint(statsById.get(activeId), op, argsArray[index]);
                    }
                }
                pageCache.set(entry.page, { annotations, statsById });
            }
        }

        for (const entry of manifest.fields) {
            const errors = [];
            const { annotations, statsById } = pageCache.get(entry.page);
            const widgets = annotations.filter(
                (annot) => annot.subtype === "Widget" && annot.fieldName === entry.name
            );
            const matched = widgets.find((annot) => rectMatches(annot.rect, entry.rect)) ??
                (widgets.length === 1 ? widgets[0] : null);
            const rectOk = Boolean(matched && rectMatches(matched.rect, entry.rect));
            if (!rectOk) {
                errors.push(`rect mismatch or missing widget for ${entry.name}`);
            }

            const group = lookupFieldGroup(fieldObjects, entry.name);
            const fieldObjOk = Array.isArray(group) && group.length > 0 && (
                entry.kind === "radio"
                    ? group.some((item) => valuesMatch(item.value, entry.expected_value))
                    : group.every((item) => valuesMatch(item.value, entry.expected_value))
            );
            const annotValueOk = Boolean(matched && valuesMatch(matched.fieldValue, entry.expected_value));
            const valueOk = fieldObjOk && annotValueOk;
            if (!valueOk) {
                const objValues = Array.isArray(group) ? group.map((item) => item.value) : null;
                errors.push(
                    `value mismatch: expected ${JSON.stringify(entry.expected_value)}, ` +
                    `fieldObjects=${JSON.stringify(objValues)}, ` +
                    `annotation=${JSON.stringify(matched?.fieldValue ?? null)}`
                );
            }

            const stats = matched
                ? (statsById.get(matched.id) ?? { showText: 0, stroke: 0, fill: 0 })
                : { showText: 0, stroke: 0, fill: 0 };
            let drawOk = false;
            let offStateOk = null;
            if (entry.kind === "checkbox") {
                if (entry.expect_ink) {
                    drawOk = stats.stroke >= 2;
                } else {
                    drawOk = stats.stroke >= 1;
                    offStateOk = stats.stroke <= 1 && stats.fill === 0 && stats.showText === 0;
                }
            } else if (entry.kind === "radio") {
                if (entry.expect_ink) {
                    drawOk = stats.stroke >= 1 && stats.fill >= 1;
                } else {
                    drawOk = stats.stroke >= 1;
                    offStateOk = stats.stroke <= 1 && stats.fill === 0 && stats.showText === 0;
                }
            } else if (entry.kind === "list") {
                drawOk = stats.showText >= 1 && stats.fill >= 1;
            } else if (entry.expect_ink) {
                drawOk = stats.showText >= 1;
            } else {
                drawOk = true;
                offStateOk = stats.showText === 0;
            }
            if (!drawOk || offStateOk === false) {
                errors.push(`unexpected paint ops: ${JSON.stringify(stats)}`);
            }

            const itemResult = {
                open: true,
                value: valueOk,
                rect: rectOk,
                draw: drawOk,
            };
            if (offStateOk !== null) {
                itemResult.off_state = offStateOk;
            }
            if (errors.length > 0) {
                itemResult.error = errors.join("; ");
            }
            results[entry.sample] = itemResult;
        }
    } catch (error) {
        for (const entry of manifest.fields) {
            results[entry.sample] = {
                open: false,
                value: false,
                rect: false,
                draw: false,
                ...(entry.expect_ink ? {} : { off_state: false }),
                error: String(error),
            };
        }
    } finally {
        await task.destroy();
    }
    return results;
}

function overlayTextPattern(expected) {
    const parts = expected.trim().split(/\s+/).filter(Boolean);
    let body = parts
        .map((part) => part.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"))
        .join("\\s*");
    if (parts.length > 0 && /^\d/.test(parts[0])) {
        body = "(?<!\\d)" + body;
    }
    if (parts.length > 0 && /\d$/.test(parts[parts.length - 1])) {
        body = body + "(?!\\d)";
    }
    return new RegExp(body);
}

function verifyOverlayText(pageText, entry, errors) {
    let ok = true;
    const normalized = pageText.replace(/\s+/g, " ");
    for (const expected of entry.expected_texts ?? []) {
        if (!overlayTextPattern(expected).test(normalized)) {
            ok = false;
            errors.push(`expected text ${JSON.stringify(expected)} not found in ${JSON.stringify(normalized)}`);
        }
    }
    for (const forbidden of entry.forbidden_texts ?? []) {
        if (overlayTextPattern(forbidden).test(normalized)) {
            ok = false;
            errors.push(`unexpected text ${JSON.stringify(forbidden)} found`);
        }
    }
    if (entry.watermark_text) {
        const minOccurrences = entry.min_occurrences ?? 1;
        const pageChars = Array.from(pageText);
        const seen = new Set();
        for (const ch of Array.from(entry.watermark_text)) {
            if (/\s/.test(ch) || seen.has(ch)) {
                continue;
            }
            seen.add(ch);
            const count = pageChars.filter((c) => c === ch).length;
            if (count < minOccurrences) {
                ok = false;
                errors.push(`watermark char ${JSON.stringify(ch)} appeared ${count} times (expected >= ${minOccurrences})`);
            }
        }
    }
    return ok;
}

async function checkOverlays(directory, manifestFile) {
    const manifest = JSON.parse(await readFile(join(directory, manifestFile), "utf8"));
    const results = {};
    const task = getDocument({
        data: new Uint8Array(await readFile(join(directory, manifest.pdf))),
        stopAtErrors: true,
        useSystemFonts: false,
        isEvalSupported: false,
    });
    try {
        const doc = await task.promise;
        const pageCache = new Map();
        for (const entry of manifest.overlays) {
            if (!pageCache.has(entry.page)) {
                const page = await doc.getPage(entry.page);
                const textContent = await page.getTextContent();
                const pageText = textContent.items
                    .map((item) => (typeof item.str === "string" ? item.str : ""))
                    .join("\n");
                const { fnArray, argsArray } = await page.getOperatorList({
                    intent: "display",
                });
                const alphaStack = [1.0];
                const textAlphas = [];
                for (const [index, op] of fnArray.entries()) {
                    if (op === OPS.save) {
                        alphaStack.push(alphaStack[alphaStack.length - 1]);
                    } else if (op === OPS.restore) {
                        if (alphaStack.length > 1) {
                            alphaStack.pop();
                        }
                    } else if (op === OPS.setGState) {
                        const pairs = argsArray[index]?.[0];
                        if (Array.isArray(pairs)) {
                            for (const pair of pairs) {
                                if (Array.isArray(pair) && pair[0] === "ca" && typeof pair[1] === "number") {
                                    alphaStack[alphaStack.length - 1] = pair[1];
                                }
                            }
                        }
                    } else if (op === OPS.showText || op === OPS.showSpacedText) {
                        textAlphas.push(alphaStack[alphaStack.length - 1]);
                    }
                }
                pageCache.set(entry.page, { pageText, textAlphas });
            }
        }

        for (const entry of manifest.overlays) {
            const errors = [];
            const { pageText, textAlphas } = pageCache.get(entry.page);
            const textOk = verifyOverlayText(pageText, entry, errors);
            const minDraws = entry.watermark_text ? (entry.min_occurrences ?? 1) : 1;
            const drawOk = textAlphas.length >= minDraws;
            if (!drawOk) {
                errors.push(`expected >= ${minDraws} showText ops, found ${textAlphas.length}`);
            }

            const itemResult = {
                open: true,
                text: textOk,
                draw: drawOk,
            };
            if (entry.opacity != null) {
                const matching = textAlphas.filter((a) => Math.abs(a - entry.opacity) < 0.01).length;
                const alphaOk = matching >= minDraws;
                if (!alphaOk) {
                    errors.push(
                        `expected >= ${minDraws} semi-transparent showText ops at ca=${entry.opacity}, ` +
                        `found ${matching} (alphas=${JSON.stringify(textAlphas)})`
                    );
                }
                itemResult.alpha = alphaOk;
            }
            if (errors.length > 0) {
                itemResult.error = errors.join("; ");
            }
            results[entry.sample] = itemResult;
        }
    } catch (error) {
        for (const entry of manifest.overlays) {
            results[entry.sample] = {
                open: false,
                text: false,
                draw: false,
                ...(entry.opacity != null ? { alpha: false } : {}),
                error: String(error),
            };
        }
    } finally {
        await task.destroy();
    }
    return results;
}

if (process.argv[2] === "--forms") {
    const directory = process.argv[3];
    const manifestFile = process.argv[4] ?? "forms_manifest.json";
    console.log("COMPAT_JSON " + JSON.stringify(await checkForms(directory, manifestFile)));
} else if (process.argv[2] === "--overlays") {
    const directory = process.argv[3];
    const manifestFile = process.argv[4] ?? "overlays_manifest.json";
    console.log("COMPAT_JSON " + JSON.stringify(await checkOverlays(directory, manifestFile)));
} else {
    const directory = process.argv[2];
    const manifestFile = process.argv[3] ?? "manifest.json";
    const samples = JSON.parse(await readFile(join(directory, manifestFile), "utf8"));
    const results = {};
    for (const sample of samples) {
        results[sample.sample] = await checkAnnotation(directory, sample);
    }
    console.log("COMPAT_JSON " + JSON.stringify(results));
}
