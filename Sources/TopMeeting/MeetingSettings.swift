import SwiftUI

struct ConnectionSettings: View {
    @EnvironmentObject var store: MeetingStore
    private var extensions: Bool { store.settingsTab == "extensions" }
    var body: some View {
        HStack(spacing:0) {
            VStack(alignment:.leading,spacing:6) {
                Text(L10n.tr("设置")).font(.system(size:22,weight:.bold)).padding(.leading,10).padding(.bottom,18)
                destination("general",label:"通用",symbol:"slider.horizontal.3")
                destination("extensions",label:"扩展",symbol:"puzzlepiece.extension")
                Spacer()
            }.foregroundStyle(MeetingStyle.ink).padding(.horizontal,12).padding(.top,25)
                .frame(width:150).background(MeetingStyle.sidebar)
            Divider()
            VStack(alignment:.leading,spacing:0) {
                Text(L10n.tr(extensions ? "扩展" : "通用")).font(.system(size:22,weight:.semibold))
                    .foregroundStyle(MeetingStyle.ink).padding(.horizontal,25).padding(.vertical,20).accessibilityAddTraits(.isHeader)
                Divider()
                if extensions { ExtensionSettings() } else { general }
            }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).background(MeetingStyle.surface)
        }.tint(MeetingStyle.accent).frame(width:760,height:640)
    }
    private func destination(_ id: String,label: String,symbol: String) -> some View {
        let selected = store.settingsTab == id
        return Button { store.settingsTab = id } label: {
            Label(L10n.tr(label),systemImage:symbol).font(.system(size:13,weight:selected ? .semibold : .regular))
                .foregroundStyle(selected ? MeetingStyle.accent : MeetingStyle.ink)
                .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,10).frame(height:34)
                .background(selected ? MeetingStyle.selected : Color.clear,in:RoundedRectangle(cornerRadius:7)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? [.isSelected] : [])
    }
    private var general: some View {
        Form {
                Section(L10n.tr("语言")) {
                    Picker(L10n.tr("界面语言"),selection:$store.interfaceLanguage) { Text(L10n.tr("简体中文")).tag("zh-Hans"); Text("English").tag("en") }
                        .onChange(of:store.interfaceLanguage) { _,_ in store.saveLanguageSettings() }
                    Picker(L10n.tr("会议识别语言"),selection:$store.speechLocale) {
                        ForEach(Array(Set(store.speechLocales + [store.speechLocale])).sorted(),id:\.self) { code in
                            Text(Locale(identifier:store.interfaceLanguage).localizedString(forIdentifier:code) ?? code).tag(code)
                        }
                    }.disabled(store.recording || store.starting || store.ending)
                        .onChange(of:store.speechLocale) { _,_ in store.saveLanguageSettings() }
                    Picker(L10n.tr("纪要语言"),selection:$store.summaryLanguage) { Text(L10n.tr("简体中文")).tag("zh-Hans"); Text("English").tag("en") }
                        .disabled(store.recording || store.busy).onChange(of:store.summaryLanguage) { _,_ in store.saveLanguageSettings() }
                    Text(L10n.tr("识别语言在下次录音生效，首次使用可能下载本机模型。语言选择不改变原始发言。"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            Section(L10n.tr("多人会议收音")) {
                Picker(L10n.tr("麦克风"),selection:$store.microphoneID) {
                    Text(L10n.tr("跟随系统默认输入")).tag(UInt32(0))
                    ForEach(store.microphones) { mic in Text(mic.name).tag(mic.id) }
                }.disabled(store.recording || store.starting || store.ending || store.replayingVoices)
                Button(L10n.tr("刷新麦克风列表")) { store.microphones = AudioDevices.inputs() }.disabled(store.recording || store.starting || store.ending || store.replayingVoices)
                HStack { Text(L10n.tr("识别增益")); Slider(value:$store.recognitionGain,in:1...6,step:0.5).disabled(store.recording || store.starting || store.ending || store.replayingVoices); Text(String(format:"%.1f×",store.recognitionGain)).monospacedDigit().frame(width:44) }
                Text(L10n.tr("录音前可调整识别增益。多人会议建议使用标准或宽谱麦克风模式，保留远处的声音。")).font(.caption).foregroundStyle(.secondary)
            }
            if store.recording && !store.captureStatus.isEmpty { Text(store.captureStatus).font(.caption).foregroundStyle(.secondary) }
        }.formStyle(.grouped).scrollContentBackground(.hidden)
    }
}
