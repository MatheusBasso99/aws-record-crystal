require "../../spec_helper"

# Sends *count* requests through *client* at once and waits for all of them.
private def describe_tables_at_once(client : Aws::DynamoDB::Client, count : Int32) : Nil
  done = Channel(Exception?).new
  count.times do
    spawn do
      client.describe_table(table_name: "T")
      done.send(nil)
    rescue error
      done.send(error)
    end
  end
  count.times { done.receive.try { |error| raise error } }
end

describe Aws::DynamoDB::Transport do
  describe "its connection pool" do
    it "reuses an idle connection" do
      ConnectionServer.open do |server|
        client = live_client(endpoint: server.endpoint)
        2.times { client.describe_table(table_name: "T") }
        server.served.should eq([1, 1])
      end
    end

    it "reconnects rather than reuse a connection idle for http_idle_timeout" do
      ConnectionServer.open do |server|
        client = live_client(endpoint: server.endpoint, http_idle_timeout: Time::Span.zero)
        2.times { client.describe_table(table_name: "T") }
        server.served.should eq([1, 2])
      end
    end

    it "reuses the connection checked in last" do
      # Connection 1 answers at once and connection 2 a moment later, so 2 is checked in last.
      ConnectionServer.open(->(number : Int32) { number == 1 ? Time::Span.zero : 50.milliseconds }) do |server|
        client = live_client(endpoint: server.endpoint)
        describe_tables_at_once(client, 2)
        client.describe_table(table_name: "T")
        server.accepted.should eq(2)
        server.served.last.should eq(2)
      end
    end

    it "retries on a new connection when the service hung up on the pooled ones" do
      ConnectionServer.open do |server|
        client = live_client(endpoint: server.endpoint)
        describe_tables_at_once(client, client.config.max_attempts)
        server.accepted.should eq(client.config.max_attempts)
        server.hang_up_idle

        # The first attempt finds a dead connection; the retry must not find the next one.
        client.describe_table(table_name: "T")
        server.accepted.should eq(client.config.max_attempts + 1)
      end
    end
  end
end
