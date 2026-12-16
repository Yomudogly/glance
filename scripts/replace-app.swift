import Foundation

// The installer verifies the signatures and bundle IDs before passing these paths.
let manager = FileManager.default
let staged = URL(fileURLWithPath: CommandLine.arguments[1])
let installed = URL(fileURLWithPath: CommandLine.arguments[2])
let destination = URL(fileURLWithPath: CommandLine.arguments[3])

do {
  let migrating = installed.path != destination.path
  if migrating {
    // moveItem refuses to overwrite an existing Glance installation.
    try manager.moveItem(at: installed, to: destination)
  }
  do {
    if manager.fileExists(atPath: destination.path) {
      _ = try manager.replaceItemAt(destination, withItemAt: staged)
    } else {
      try manager.moveItem(at: staged, to: destination)
    }
  } catch {
    if migrating && manager.fileExists(atPath: destination.path) {
      try manager.moveItem(at: destination, to: installed)
    }
    throw error
  }
} catch {
  FileHandle.standardError.write(
    Data("Glance installation failed. Check the installation paths and available space.\n".utf8))
  exit(1)
}
