import SwiftUI
import AVFoundation

struct StudyTranslation: View {
    let text: StudyText
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text.en).textSelection(.enabled)
            if let zh = text.zh { Text(zh).font(.subheadline).foregroundStyle(.secondary) }
        }
    }
}

struct StudyExercises: View {
    @Environment(ReaderClient.self) private var client
    let level: DailyLesson.Level
    let material: StudyMaterial
    let extra: DailyLesson.Practice?
    let key: String
    var notes = false
    var markCount = 0
    @State private var grasp = ""
    @State private var issue = ""
    @State private var receipt = ""

    var body: some View {
        if !notes {
        DisclosureGroup("学习计划") {
            VStack(alignment: .leading, spacing: 12) {
                let tasks = material.tasks ?? level.plan ?? []
                ForEach(tasks.indices, id: \.self) { i in
                    let id = key + ".task.\(i)"
                    let done = client.study.completed.contains(id)
                    Button {
                        if done { client.study.completed.remove(id) } else { client.study.completed.insert(id) }
                    } label: {
                        HStack {
                            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                            StudyTranslation(text: tasks[i])
                        }
                    }
                }
                if let checkpoint = level.checkpoint { StudyTranslation(text: checkpoint) }
            }.padding(.vertical)
        }
        if let questions = material.questions, !questions.isEmpty {
            DisclosureGroup("听力练习 · \(questions.count) 题") {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(questions.indices, id: \.self) { i in
                        StudyTranslation(text: questions[i])
                        if let answers = material.answers, answers.indices.contains(i) {
                            DisclosureGroup("查看答案") { StudyTranslation(text: answers[i]) }
                        }
                    }
                    ForEach(Array((material.extraExercises ?? []).enumerated()), id: \.offset) { _, item in
                        StudyTranslation(text: item.question)
                        DisclosureGroup("查看答案") { StudyTranslation(text: item.answer) }
                    }
                    Stepper("答对 \(client.study.scores[key] ?? 0) / \(questions.count)",
                            value: Binding(get: { client.study.scores[key] ?? 0 }, set: { client.study.scores[key] = $0 }), in: 0...questions.count)
                }.padding(.vertical)
            }
        }
        DisclosureGroup("重点词汇") {
            ForEach(Array((level.vocabulary ?? []).enumerated()), id: \.offset) { _, word in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(word.term).bold()
                        Spacer()
                        let item = ReaderDefinition(word: word.term, phonetic: nil, meanings: [word.meaning.en, word.meaning.zh].compactMap { $0 })
                        let saved = client.study.words.contains { $0.id == item.id }
                        Button(saved ? "已加入" : "加入生词本") {
                            client.study.words.insert(.init(definition: item, context: word.example.en), at: 0)
                        }.disabled(saved)
                    }
                    StudyTranslation(text: word.meaning)
                    StudyTranslation(text: word.example)
                    Divider()
                }.padding(.top, 8)
            }
        }
        if let extra {
            DisclosureGroup("每日技巧与加练") {
                VStack(alignment: .leading, spacing: 8) {
                    if let tip = extra.tip {
                        StudyTranslation(text: tip.title).bold()
                        StudyTranslation(text: tip.explanation)
                        StudyTranslation(text: tip.example)
                    }
                    if let form = extra.wordFormation {
                        Text(form.form).bold()
                        StudyTranslation(text: form.meaning)
                        StudyTranslation(text: form.example)
                    }
                    if let drill = extra.drill {
                        StudyTranslation(text: drill.question)
                        DisclosureGroup("查看答案") { StudyTranslation(text: drill.answer) }
                    }
                }
            }
        }
        } else {
        Text("听力笔记").font(.headline)
        TextField("记下听到的表达或没听清的地方…", text: Binding(get: { client.study.notes[key] ?? "" }, set: { client.study.notes[key] = $0 }), axis: .vertical)
            .lineLimit(3...8).padding().background(ReaderTheme.surface, in: .rect(cornerRadius: 12))
        Picker("第一遍听懂多少", selection: $grasp) {
            Text("选填").tag(""); Text("只听懂一点").tag("low"); Text("听懂大意").tag("mid"); Text("基本听懂").tag("high")
        }.pickerStyle(.menu)
        Picker("主要难点", selection: $issue) {
            Text("选填").tag(""); Text("连读和发音").tag("sounds"); Text("语速").tag("speed"); Text("词汇").tag("words"); Text("细节").tag("details")
        }.pickerStyle(.menu)
        Button("提交听力反馈") {
            Task {
                let signals: [String: Any] = ["kind": "listening", "grasp": grasp, "issue": issue, "marks": markCount]
                do {
                    _ = try await client.data("assistant", ["action": "feedback", "page": "/english", "signals": signals])
                    receipt = "已同步学习反馈，笔记仅存于本机。"
                } catch { receipt = "学习反馈未同步，请重试。" }
            }
        }.buttonStyle(.bordered)
        if !receipt.isEmpty { Text(receipt).font(.footnote) }
        }
    }
}

struct VocabularyBook: View {
    @Environment(ReaderClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var question: VocabularyQuestion?
    @State private var selected: String?
    @State private var synth = AVSpeechSynthesizer()
    @State private var removal: ReaderStudy.Entry?
    @State private var lookup = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                Button { dismiss() } label: { Text("返回").readerButton() }
                VStack(alignment: .leading, spacing: 12) {
                    Text("Vocabulary quiz").font(ReaderTheme.title(24))
                    if let question { quiz(question) }
                    else { Text("Save a word with an English definition to start reviewing.") }
                }.readerCard()
                VStack(alignment: .leading, spacing: 12) {
                    Text("Saved words").font(ReaderTheme.title(24))
                    Button { lookup = true } label: { Text("Look up a word or sentence").readerButton() }
                    if client.study.words.isEmpty { Text("Save a word from a lesson or look one up here.") }
                    ForEach(client.study.words) { item in
                        Divider()
                        HStack {
                            Text(item.definition.word).font(.headline)
                            Spacer()
                            Button { removal = item } label: { Text("Remove").readerButton(height: 32) }
                        }
                        Text(item.definition.english.isEmpty ? "No English definition available." : item.definition.english.joined(separator: " / "))
                        context(item)
                        if item.attempts > 0 { Text("\(item.correct) / \(item.attempts) correct").font(.footnote) }
                    }
                    Text("Definitions from the lessons and [ECDICT](https://github.com/skywind3000/ECDICT).")
                        .font(.footnote).foregroundStyle(ReaderTheme.muted)
                }.readerCard()
            }.padding()
        }
        .buttonStyle(.plain).foregroundStyle(ReaderTheme.ink).background(ReaderTheme.canvas)
        .task(id: client.study.words.map(\.id)) { await prepare() }
        .onDisappear { synth.stopSpeaking(at: .immediate) }
        .sheet(isPresented: $lookup) {
            ReaderLookup(request: LookupRequest(text: "", context: ""), showBookLink: false).environment(client)
        }
        .confirmationDialog("从生词本移除？", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal) { entry in
            Button("移除", role: .destructive) { client.study.words.removeAll { $0.id == entry.id } }
        }
    }

    @ViewBuilder private func context(_ item: ReaderStudy.Entry) -> some View {
        if !item.context.isEmpty, item.context.range(of: #"\p{Han}"#, options: .regularExpression) == nil {
            Text(item.context).font(.subheadline).foregroundStyle(ReaderTheme.muted)
        }
    }

    @ViewBuilder private func quiz(_ current: VocabularyQuestion) -> some View {
        Text("Choose the definition that matches the word.")
        HStack {
            Text(current.word).font(ReaderTheme.title(28))
            Button("Pronounce", systemImage: "speaker.wave.2") {
                let phrase = AVSpeechUtterance(string: current.word)
                phrase.voice = AVSpeechSynthesisVoice(language: "en-US")
                synth.stopSpeaking(at: .immediate)
                synth.speak(phrase)
            }.labelStyle(.iconOnly).foregroundStyle(ReaderTheme.pine)
        }
        ForEach(current.options, id: \.self) { option in
            let right = option == current.answer
            let color = selected == nil ? ReaderTheme.line : right ? ReaderTheme.pine : option == selected ? .red : ReaderTheme.line
            Button {
                guard selected == nil, let index = client.study.words.firstIndex(where: { $0.id == current.id }) else { return }
                selected = option
                var item = client.study.words[index]
                item.attempts += 1
                item.reviewed = Date()
                if right { item.correct += 1 }
                client.study.words[index] = item
            } label: {
                Text(option).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(color.opacity(0.1), in: .rect(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(color) }
            }.disabled(selected != nil)
        }
        if let selected {
            Text(selected == current.answer ? "Correct." : "Correct answer: " + current.answer).bold()
            if let item = client.study.words.first(where: { $0.id == current.id }) { context(item) }
            Button {
                self.selected = nil
                question = VocabularyQuestion(client.study.words, excluding: current.id)
            } label: { Text("Next word").readerButton(filled: true) }
        }
    }

    private func prepare() async {
        struct Result: Decodable { let entry: ReaderDefinition? }
        if !client.study.words.contains(where: { $0.id == question?.id }) {
            selected = nil
            question = VocabularyQuestion(client.study.words)
        }
        for item in client.study.words where item.definition.english.isEmpty {
            if Task.isCancelled { return }
            guard let word = item.id.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
                  let result: Result = try? await client.json("dictionary?q=\(word)&lang=en"),
                  let english = result.entry?.english, !english.isEmpty, !Task.isCancelled,
                  let i = client.study.words.firstIndex(where: { $0.id == item.id }) else { continue }
            let original = item.definition
            client.study.words[i].definition = ReaderDefinition(word: original.word, phonetic: original.phonetic,
                                                                 meanings: original.meanings + english)
            if question == nil { question = VocabularyQuestion(client.study.words) }
        }
    }
}
