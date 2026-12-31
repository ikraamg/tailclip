RSpec.describe Center do
  subject(:app) { described_class }

  let(:listener) { [] }
  let(:post_text) { post '/clip', 'hello', 'CONTENT_TYPE' => 'text/plain', 'HTTP_X_DEVICE' => 'macbook' }

  describe 'POST /clip' do
    it 'answers 204' do
      post_text
      expect(last_response.status).to eq 204
    end

    it 'stores the clip' do
      post_text
      get '/clip'
      expect(last_response.body).to eq 'hello'
    end

    it 'keeps the content type' do
      post '/clip', 'png-bytes', 'CONTENT_TYPE' => 'image/png', 'HTTP_X_DEVICE' => 'macbook'
      get '/clip'
      expect(last_response.content_type).to eq 'image/png'
    end

    it 'tells listeners which device sent it' do
      described_class.listeners << listener
      post_text
      expect(listener.first).to eq "event: clip\ndata: #{{ type: 'text/plain', device: 'macbook', seq: described_class.clip[:seq] }.to_json}\n\n"
    end

    it 'numbers clips in order' do
      described_class.listeners << listener
      2.times { post '/clip', 'hello', 'CONTENT_TYPE' => 'text/plain', 'HTTP_X_DEVICE' => 'macbook' }
      first, second = listener.map { it[/"seq":(\d+)/, 1].to_i }
      expect(second).to eq first + 1
    end

    it 'numbers clips above the earlier ones after a restart, because Sync skips numbers it has passed' do
      2.times { post '/clip', 'hello', 'CONTENT_TYPE' => 'text/plain', 'HTTP_X_DEVICE' => 'macbook' }
      before_restart = described_class.clip[:seq]
      allow(Time).to receive(:now).and_return(Time.now + 60)
      described_class.reset!
      post '/clip', 'hello', 'CONTENT_TYPE' => 'text/plain', 'HTTP_X_DEVICE' => 'macbook'
      expect(described_class.clip[:seq]).to be > before_restart
    end

    it 'rejects a type it cannot store' do
      post '/clip', '<b>hi</b>', 'CONTENT_TYPE' => 'text/html', 'HTTP_X_DEVICE' => 'macbook'
      expect(last_response.status).to eq 415
    end

    it 'rejects a clip without a device' do
      post '/clip', 'hello', 'CONTENT_TYPE' => 'text/plain'
      expect(last_response.status).to eq 400
    end

    it 'rejects an empty clip' do
      post '/clip', '', 'CONTENT_TYPE' => 'text/plain', 'HTTP_X_DEVICE' => 'macbook'
      expect(last_response.status).to eq 400
    end

    it 'rejects a clip over the size cap' do
      stub_const('Center::MAX_BYTES', 4)
      post_text
      expect(last_response.status).to eq 413
    end
  end

  describe 'GET /clip' do
    it 'answers 404 before anything is sent' do
      get '/clip'
      expect(last_response.status).to eq 404
    end

    it 'names the device and sequence in headers' do
      post_text
      get '/clip'
      expect(last_response.headers.slice('x-device', 'x-seq')).to eq('x-device' => 'macbook', 'x-seq' => described_class.clip[:seq].to_s)
    end

    it 'is never cached' do
      post_text
      get '/clip'
      expect(last_response.headers['cache-control']).to eq 'no-store'
    end
  end

  describe 'GET /events' do
    include_context 'with a running server'

    let(:socket) { open_events }

    after { socket.close unless socket.closed? }

    it 'is an event stream' do
      expect(socket_headers).to include 'content-type: text/event-stream'
    end

    it 'registers the connection as a listener' do
      socket_headers
      expect(described_class.listeners.size).to eq 1
    end

    it 'greets a new connection at once' do
      socket_headers
      expect(socket.gets).to eq ": connected\n"
    end

    it 'pushes each clip as it arrives' do
      socket_headers
      2.times { socket.gets }
      post_text
      expect(socket.gets).to eq "event: clip\n"
    end

    it 'forgets a listener whose connection has closed' do
      socket_headers
      socket.close
      2.times { described_class.heartbeat && sleep(0.2) }
      expect(described_class.listeners).to be_empty
    end
  end

  describe 'host authorization' do
    it 'refuses a host that is not the tailnet or localhost, so a rebound domain cannot reach the clip' do
      get '/clip', {}, 'HTTP_HOST' => 'evil.example:8788'
      expect(last_response.status).to eq 403
    end

    it 'admits the tailnet name' do
      get '/clip', {}, 'HTTP_HOST' => 'center.tail0000.ts.net:8443'
      expect(last_response.status).to eq 404
    end

    it 'admits localhost, where Tailscale Serve and the specs connect from' do
      get '/clip', {}, 'HTTP_HOST' => '127.0.0.1:8788'
      expect(last_response.status).to eq 404
    end
  end

  describe 'login allowlist' do
    let(:as_login) { ->(login) { get '/clip', {}, 'HTTP_TAILSCALE_USER_LOGIN' => login } }

    context 'when TAILCLIP_LOGINS names who may use Center' do
      before { stub_const('Center::LOGINS', ['me@example.com']) }

      it 'refuses another tailnet login' do
        as_login.call('them@example.com')
        expect(last_response.status).to eq 403
      end

      it 'admits a listed login' do
        as_login.call('me@example.com')
        expect(last_response.status).to eq 404
      end

      it 'admits a request with no login, which only this Mac can make' do
        get '/clip'
        expect(last_response.status).to eq 404
      end
    end

    it 'admits every login when the list is empty' do
      as_login.call('them@example.com')
      expect(last_response.status).to eq 404
    end
  end

  describe 'GET /' do
    it 'serves the page' do
      get '/'
      expect(last_response.body).to include '<textarea'
    end
  end
end
