import InterLineCore
import ReadiumNavigator
import ReadiumShared
import CurlEngine
import ComicFeature

extension ReaderSettings {
    var fontDeclarations: [AnyHTMLFontFamilyDeclaration] {
        guard let url = importedFont?.url, let file = FileURL(url: url) else { return [] }
        return [CSSFontFamilyDeclaration(fontFamily: "InterLineLocal", alternates: [.serif],
                                          fontFaces: [CSSFontFace(file: file)]).eraseToAnyHTMLFontFamilyDeclaration()]
    }
}
