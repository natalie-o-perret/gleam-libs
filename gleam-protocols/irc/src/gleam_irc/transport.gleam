pub type Socket

pub type Listener

@external(erlang, "irc_transport_ffi", "connect")
pub fn connect(host: String, port: Int, tls: Bool) -> Result(Socket, String)

@external(erlang, "irc_transport_ffi", "send")
pub fn send(socket: Socket, data: BitArray) -> Result(Nil, String)

@external(erlang, "irc_transport_ffi", "receive_line")
pub fn receive_line(socket: Socket) -> Result(String, String)

@external(erlang, "irc_transport_ffi", "close")
pub fn close(socket: Socket) -> Nil

@external(erlang, "irc_transport_ffi", "listen")
pub fn listen_loopback(port: Int) -> Result(#(Listener, Int), String)

@external(erlang, "irc_transport_ffi", "accept")
pub fn accept(listener: Listener) -> Result(Socket, String)

@external(erlang, "irc_transport_ffi", "close_listener")
pub fn close_listener(listener: Listener) -> Nil
