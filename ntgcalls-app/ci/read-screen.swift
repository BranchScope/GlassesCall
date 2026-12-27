// Prints the text on a screenshot, line by line.
import AppKit
import Vision

guard
    CommandLine.arguments.count == 2,
    let image = NSImage(contentsOfFile: CommandLine.arguments[1])?.cgImage(forProposedRect: nil, context: nil, hints: nil)
else {
    print("error: cannot open the screenshot")
    exit(1)
}
let request = VNRecognizeTextRequest()
request.recognitionLevel = .accurate
try VNImageRequestHandler(cgImage: image).perform([request])
for line in request.results ?? [] {
    print(line.topCandidates(1).first?.string ?? "")
}
