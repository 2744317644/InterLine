import SwiftUI
import InterLineCore
import CurlEngine
import ComicFeature

protocol ReadingOption: CaseIterable, Hashable {
    var displayName: String { get }
}
extension ReaderParagraphIndent: ReadingOption {}
extension ReaderTextAlign: ReadingOption {}
extension ReaderFontWeight: ReadingOption {}
extension ReaderProgressUnit: ReadingOption {
    var displayName: String { label }
}

struct ReadingOptionPicker<Option: ReadingOption>: View {
    let title: String
    @Binding var selection: Option
    @Environment(\.dynamicTypeSize) private var typeSize

    private var picker: some View {
        Picker(title, selection: $selection) {
            ForEach(Array(Option.allCases), id: \.self) { option in
                Text(option.displayName).tag(option)
            }
        }
        .labelsHidden()
        .accessibilityLabel(title)
        .accessibilityValue(selection.displayName)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline)
            if typeSize > .xLarge {
                picker.pickerStyle(.menu)
            } else {
                ViewThatFits(in: .horizontal) {
                    picker.pickerStyle(.segmented).frame(minWidth: 258)
                    picker.pickerStyle(.menu)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .appSensoryFeedback(.selection, trigger: selection)
    }
}
