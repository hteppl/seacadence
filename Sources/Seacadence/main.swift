import Foundation

var version: String { "0.4.0" }
switch CommandLine.arguments.dropFirst().first {
case "--version": print(version)
case "--transcribe":
    do {
        try Benchmark.run(Array(CommandLine.arguments.dropFirst(2)))
    } catch {
        FileHandle.standardError.write(Data("""
        Transcription failed (\(error)).
        Usage: Seacadence --transcribe mono-16k.wav auto|ru|en|uk|fr|de|es|it|pt|pl|cs|sk [--preferred code] [--languages ru,en,uk] [--hint term] [--weight score] [--runs count]\n
        """.utf8))
        exit(1)
    }
default:
    runApp()
}
