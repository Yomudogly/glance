import Foundation
import Network

/// A single-use HTTP listener. Network callbacks are confined to the main actor
/// so only one valid response can consume the pending authorization.
@MainActor
final class Loopback {
  struct Callback: Sendable {
    let redirect: String
    let code: String
  }

  private var listener: NWListener?
  private var pending: CheckedContinuation<Callback, Error>?
  private var clients: [ObjectIdentifier: NWConnection] = [:]
  private var timeoutTask: Task<Void, Never>?
  private var used = false
  private var opened = false

  func receive(
    state: String, timeout: Duration = .seconds(180),
    open: @escaping @MainActor @Sendable (String) -> Bool
  ) async throws -> Callback {
    guard !used else { throw AuthError.busy }
    used = true
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
    parameters.requiredInterfaceType = .loopback
    guard let listener = try? NWListener(using: parameters) else { throw AuthError.listener }
    self.listener = listener
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        pending = continuation
        guard !Task.isCancelled else { return finish(.failure(.cancelled)) }
        timeoutTask = Task { [weak self] in
          do { try await Task.sleep(for: timeout) } catch { return }
          self?.finish(.failure(.timeout))
        }
        listener.stateUpdateHandler = { [weak self] update in
          MainActor.assumeIsolated { [weak self] in
            guard let self, pending != nil else { return }
            switch update {
            case .ready:
              guard !opened else { return }
              opened = true
              guard let port = self.listener?.port else { return finish(.failure(.listener)) }
              if !open("http://127.0.0.1:\(port.rawValue)/") { finish(.failure(.browser)) }
            case .failed, .cancelled: finish(.failure(.listener))
            default: break
            }
          }
        }
        listener.newConnectionHandler = { [weak self] client in
          MainActor.assumeIsolated { [weak self] in
            guard let self, let port = self.listener?.port, clients.count < 8 else {
              return client.cancel()
            }
            let id = ObjectIdentifier(client)
            clients[id] = client
            client.start(queue: .main)
            read(client, data: Data(), state: state, port: port.rawValue)
            Task { [weak self] in
              try? await Task.sleep(for: .seconds(5))
              self?.clients.removeValue(forKey: id)?.cancel()
            }
          }
        }
        listener.start(queue: .main)
      }
    } onCancel: {
      Task { @MainActor in self.finish(.failure(.cancelled)) }
    }
  }

  private func finish(_ result: Result<Callback, AuthError>) {
    guard let pending else { return }
    self.pending = nil
    listener?.cancel()
    listener = nil
    timeoutTask?.cancel()
    timeoutTask = nil
    for client in clients.values { client.cancel() }
    clients.removeAll()
    pending.resume(with: result.mapError { $0 as Error })
  }

  private func read(_ client: NWConnection, data: Data, state: String, port: UInt16) {
    let limit = 16 * 1024
    client.receive(minimumIncompleteLength: 1, maximumLength: limit - data.count) {
      [weak self] chunk, _, done, error in
      MainActor.assumeIsolated { [weak self] in
        guard let self, pending != nil, clients[ObjectIdentifier(client)] != nil else {
          return client.cancel()
        }
        let buffer = data + (chunk ?? Data())
        if buffer.count < limit, buffer.range(of: Data("\r\n\r\n".utf8)) == nil, !done, error == nil
        {
          return read(client, data: buffer, state: state, port: port)
        }
        clients[ObjectIdentifier(client)] = nil
        let result = Self.parse(buffer, state: state, port: port)
        let ok = (try? result?.get()) != nil
        let body =
          ok
          ? "Google response received. Return to Glance to finish connecting."
          : "Sign-in could not finish. Return to Glance and try again."
        let response = [
          ok ? "HTTP/1.1 200 OK" : "HTTP/1.1 400 Bad Request",
          "Content-Type: text/plain; charset=utf-8", "Cache-Control: no-store",
          "Referrer-Policy: no-referrer", "Content-Security-Policy: default-src 'none'",
          "Connection: close", "Content-Length: \(body.utf8.count)", "", body,
        ].joined(separator: "\r\n")
        client.send(
          content: Data(response.utf8), completion: .contentProcessed { _ in client.cancel() })
        if let result { finish(result) }
      }
    }
  }

  /// Invalid requests (including prefetches and unrelated local traffic) do not consume consent.
  nonisolated static func parse(_ data: Data, state: String, port: UInt16) -> Result<
    Callback, AuthError
  >? {
    guard data.count <= 16 * 1024, let request = String(data: data, encoding: .ascii),
      request.hasSuffix("\r\n\r\n")
    else { return nil }
    let lines = request.dropLast("\r\n\r\n".count).components(separatedBy: "\r\n")
    guard let first = lines.first else { return nil }
    let parts = first.components(separatedBy: " ")
    guard parts.count == 3, parts[0] == "GET", parts[2] == "HTTP/1.1",
      parts[1].hasPrefix("/?"), !parts[1].contains("#")
    else { return nil }
    var hostSeen = false
    for line in lines.dropFirst() {
      guard let colon = line.firstIndex(of: ":"), !line.contains(where: \.isNewline) else {
        return nil
      }
      let name = line[..<colon].lowercased()
      guard !name.isEmpty, !name.contains(where: \.isWhitespace) else { return nil }
      switch name {
      case "host":
        let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        guard !hostSeen, value == "127.0.0.1:\(port)" else { return nil }
        hostSeen = true
      case "content-length":
        guard line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces) == "0" else {
          return nil
        }
      case "transfer-encoding": return nil
      default: break
      }
    }
    guard hostSeen,
      let items = URLComponents(string: parts[1], encodingInvalidCharacters: false)?.queryItems
    else { return nil }
    var fields: [String: String] = [:]
    for item in items {
      guard fields[item.name] == nil else { return nil }
      fields[item.name] = item.value ?? ""
    }
    guard fields["state"] == state else { return nil }
    if let error = fields["error"], fields["code"] == nil {
      if let subtype = fields["error_subtype"], AuthError.fromGoogle(subtype) != .invalidResponse {
        return .failure(AuthError.fromGoogle(subtype))
      }
      return .failure(AuthError.fromGoogle(error))
    }
    guard fields["error"] == nil, let code = fields["code"], !code.isEmpty, code.count <= 4096,
      code.utf8.allSatisfy({ (33...126).contains($0) })
    else { return nil }
    return .success(Callback(redirect: "http://127.0.0.1:\(port)/", code: code))
  }
}
