/* global PDFDocument, scriptArgs, print */

function streamText(object) {
    var buffer = object.readStream();
    var text = "";
    for (var i = 0; i < buffer.length; ++i) {
        text += String.fromCharCode(buffer[i]);
    }
    return text;
}

function inherited(dict, key) {
    var cur = dict;
    for (var depth = 0; depth < 64 && cur && cur.isDictionary(); ++depth) {
        var val = cur[key];
        if (val && !val.isNull()) {
            return val;
        }
        cur = cur.Parent;
    }
    return null;
}

function fieldName(dict) {
    var parts = [];
    var cur = dict;
    for (var depth = 0; depth < 64 && cur && cur.isDictionary(); ++depth) {
        if (cur.T && cur.T.isString()) {
            parts.unshift(cur.T.asString());
        }
        cur = cur.Parent;
    }
    return parts.join(".");
}

function decodeValue(val) {
    if (!val || val.isNull()) {
        return null;
    }
    if (val.isString()) {
        return val.asString();
    }
    if (val.isName()) {
        return val.asName();
    }
    if (val.isArray()) {
        var out = [];
        for (var i = 0; i < val.length; ++i) {
            out.push(decodeValue(val[i]));
        }
        return out;
    }
    return null;
}

function extractEmbeddedCmap(appearance, item) {
    if (!appearance || !appearance.isStream()) {
        return;
    }
    item.appearance = streamText(appearance);
    // Resolve the font selected by the appearance, rather than the page font.
    var fontName = /\/([^\s]+)\s+[\d.]+\s+Tf\b/.exec(item.appearance);
    if (fontName && appearance.Resources && appearance.Resources.isDictionary() &&
        appearance.Resources.Font && appearance.Resources.Font.isDictionary()) {
        var font = appearance.Resources.Font[fontName[1]];
        if (font && font.isDictionary() && font.DescendantFonts && font.DescendantFonts.isArray() &&
            font.DescendantFonts.length > 0) {
            var desc = font.DescendantFonts[0];
            var embedded = desc && desc.FontDescriptor ? desc.FontDescriptor.FontFile3 : null;
            if (embedded && embedded.isStream() && font.ToUnicode && font.ToUnicode.isStream()) {
                item.cmap = streamText(font.ToUnicode);
            }
        }
    }
}

if (scriptArgs[0] === "--forms") {
    var doc = new PDFDocument(scriptArgs[1]);
    var trailer = doc.getTrailer();
    var root = trailer ? trailer.Root : null;
    var acro = root && root.isDictionary() ? root.AcroForm : null;
    var needAppearances = Boolean(
        acro && acro.isDictionary() && acro.NeedAppearances &&
        acro.NeedAppearances.isBoolean() && acro.NeedAppearances.asBoolean()
    );
    var widgets = [];
    var pageCount = doc.countPages();
    for (var p = 0; p < pageCount; ++p) {
        var pageDict = doc.findPage(p);
        var pageAnnots = pageDict ? pageDict.Annots : null;
        if (!pageAnnots || !pageAnnots.isArray()) {
            continue;
        }
        for (var j = 0; j < pageAnnots.length; ++j) {
            var annot = pageAnnots[j];
            if (!annot || !annot.isDictionary() || !annot.Subtype || !annot.Subtype.isName() ||
                annot.Subtype.asName() !== "Widget") {
                continue;
            }
            var rectObj = annot.Rect;
            var rect = null;
            if (rectObj && rectObj.isArray() && rectObj.length === 4) {
                rect = [
                    rectObj[0].asNumber(),
                    rectObj[1].asNumber(),
                    rectObj[2].asNumber(),
                    rectObj[3].asNumber()
                ];
            }
            var ftObj = inherited(annot, "FT");
            var asState = annot.AS && annot.AS.isName() ? annot.AS.asName() : null;
            var widgetItem = {
                page: p + 1,
                name: fieldName(annot),
                field_type: ftObj && ftObj.isName() ? ftObj.asName() : null,
                value: decodeValue(inherited(annot, "V")),
                as_state: asState,
                rect: rect,
                has_ap: false
            };
            var ap = annot.AP;
            if (ap && ap.isDictionary() && ap.N) {
                if (ap.N.isStream()) {
                    widgetItem.has_ap = true;
                    extractEmbeddedCmap(ap.N, widgetItem);
                } else if (ap.N.isDictionary() && asState) {
                    // 状態名が "1" のような数字だと N[asState] は配列添字として扱われるため get() を使う。
                    var stateStream = ap.N.get(asState);
                    if (stateStream && stateStream.isStream()) {
                        widgetItem.has_ap = true;
                    }
                }
            }
            widgets.push(widgetItem);
        }
    }
    print("COMPAT_JSON " + JSON.stringify({
        need_appearances: needAppearances,
        widgets: widgets
    }));
} else if (scriptArgs[0] === "--overlays") {
    var doc = new PDFDocument(scriptArgs[1]);
    var pages = [];
    var pageCount = doc.countPages();
    for (var p = 0; p < pageCount; ++p) {
        var page = doc.loadPage(p);
        var text = page.toStructuredText().asText();
        var pageDict = doc.findPage(p);
        var res = pageDict ? inherited(pageDict, "Resources") : null;
        var hasEmbeddedToUnicode = false;
        var extGStates = [];
        if (res && res.isDictionary()) {
            if (res.Font && res.Font.isDictionary()) {
                res.Font.forEach(function (font) {
                    if (font && font.isDictionary() && font.DescendantFonts &&
                        font.DescendantFonts.isArray() && font.DescendantFonts.length > 0) {
                        var desc = font.DescendantFonts[0];
                        var embedded = desc && desc.FontDescriptor ? desc.FontDescriptor.FontFile3 : null;
                        if (embedded && embedded.isStream() && font.ToUnicode && font.ToUnicode.isStream()) {
                            hasEmbeddedToUnicode = true;
                        }
                    }
                });
            }
            if (res.ExtGState && res.ExtGState.isDictionary()) {
                res.ExtGState.forEach(function (gs, key) {
                    if (gs && gs.isDictionary()) {
                        var ca = gs.ca && gs.ca.isNumber() ? gs.ca.asNumber() : null;
                        var strokeCa = gs.CA && gs.CA.isNumber() ? gs.CA.asNumber() : null;
                        extGStates.push({
                            name: key,
                            ca: ca,
                            CA: strokeCa
                        });
                    }
                });
            }
        }
        pages.push({
            page: p + 1,
            text: text,
            has_embedded_tounicode: hasEmbeddedToUnicode,
            ext_gstates: extGStates
        });
    }
    print("COMPAT_JSON " + JSON.stringify({ pages: pages }));
} else {
    var document = new PDFDocument(scriptArgs[0]);
    var annotations = document.findPage(Number(scriptArgs[1]) - 1).Annots;
    var result = [];
    for (var i = 0; i < annotations.length; ++i) {
        var annotation = annotations[i];
        var item = {
            subtype: annotation.Subtype.asName(),
            contents: annotation.Contents.asString()
        };
        if (item.subtype === "FreeText" || item.subtype === "Stamp") {
            extractEmbeddedCmap(annotation.AP.N, item);
        }
        result.push(item);
    }
    print("COMPAT_JSON " + JSON.stringify(result));
}
