require "socket"

# A local stand-in for the DynamoDB endpoint that shows how a client uses its connections. It answers
# every request with `{}` over keep-alive connections numbered in the order they were accepted, records
# which connection served each request, and can hang up on the idle ones the way a service does.
#
# webmock only lets the client reach it once `WebMock.allow_net_connect = true`.
class ConnectionServer
  # The number of the connection (1 for the first accepted) that served each request, in order.
  getter served = [] of Int32

  # How many connections it accepted.
  getter accepted = 0

  @server = TCPServer.new("127.0.0.1", 0)
  @idle = {} of Int32 => TCPSocket

  # Connection *number* waits `delay.call(number)` before answering each request, so that requests
  # sent together overlap and each gets a connection of its own.
  def initialize(@delay : Proc(Int32, Time::Span) = ->(_number : Int32) { 20.milliseconds })
    spawn accept_loop
  end

  def endpoint : String
    "http://127.0.0.1:#{@server.local_address.port}"
  end

  # Resets every connection that is waiting for a request. The client is not told: it finds out when
  # it next uses the connection. A reset rather than a FIN, because webmock's real-connection path
  # raises a plain `Exception` at a clean end of stream where `HTTP::Client` raises an `IO::Error`.
  def hang_up_idle : Nil
    @idle.each_value do |socket|
      socket.linger = 0
      socket.close
    end
    @idle.clear
  end

  def close : Nil
    hang_up_idle
    @server.close
  end

  private def accept_loop : Nil
    while socket = @server.accept?
      @accepted += 1
      spawn serve(socket, @accepted)
    end
  end

  # Yields a running server that clients may connect to, closing it afterwards.
  def self.open(delay : Proc(Int32, Time::Span)? = nil, &) : Nil
    WebMock.allow_net_connect = true
    server = delay ? new(delay) : new
    begin
      yield server
    ensure
      server.close
    end
  end

  private def serve(socket : TCPSocket, number : Int32) : Nil
    loop do
      @idle[number] = socket
      request = HTTP::Request.from_io(socket)
      @idle.delete(number)
      break unless request.is_a?(HTTP::Request)
      request.body.try(&.skip_to_end)
      @served << number
      sleep @delay.call(number)
      socket << "HTTP/1.1 200 OK\r\nContent-Type: application/x-amz-json-1.0\r\nContent-Length: 2\r\n\r\n{}"
      socket.flush
    end
  rescue IO::Error
  ensure
    socket.close unless socket.closed?
  end
end
