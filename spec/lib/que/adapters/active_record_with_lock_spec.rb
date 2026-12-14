# frozen_string_literal: true

require "spec_helper"

RSpec.describe Que::Adapters::ActiveRecordWithLock, :active_record_with_lock do
  subject(:adapter) do
    described_class.new(job_connection_pool: JobRecord.connection_pool,
                        lock_connection_pool: LockDatabaseRecord.connection_pool)
  end

  before do
    described_class::FindJobHitTotal.values.each { |labels, _| labels.clear }
  end

  context "with enqueued jobs" do
    before do
      10.times do
        FakeJob.enqueue(1)
      end
    end

    it "sets correct metric values" do
      expect(JobRecord.connection_pool.db_config.env_name).to eq("default")
      expect(LockDatabaseRecord.connection_pool.db_config.env_name).to eq("lock")
      expect(QueJob.count).to eq(10)
      with_workers(5) { wait_for_jobs_to_be_worked }
      expect(QueJob.count).to eq(0)
      expect(described_class::FindJobHitTotal.values[{ :queue => "default", :job_hit => "true" }]).to eq(10.0)
    end
  end

  describe "#prepared_statements?" do
    def build(**opts)
      described_class.new(job_connection_pool: JobRecord.connection_pool,
                          lock_connection_pool: LockDatabaseRecord.connection_pool,
                          **opts)
    end

    after { Que.disable_prepared_statements = false }

    it "defers to Que.disable_prepared_statements by default" do
      expect(build.prepared_statements?).to be(true)
      Que.disable_prepared_statements = true
      expect(build.prepared_statements?).to be(false)
    end

    it "can be disabled per adapter" do
      expect(build(prepared_statements: false).prepared_statements?).to be(false)
    end

    it "can be enabled per adapter despite the global flag" do
      Que.disable_prepared_statements = true
      expect(build(prepared_statements: true).prepared_statements?).to be(true)
    end
  end

  describe ".lock_job_with_lock_database" do
    subject(:lock_job) { adapter.lock_job_with_lock_database("default", 0) }

    context "with no jobs enqueued" do
      it "exists the loop and sets correct metric values" do
        expect(QueJob.count).to eq(0)
        locked_job = lock_job
        expect(locked_job).to eq([])
        expect(described_class::FindJobHitTotal.values[{ :queue => "default", :job_hit => "true" }]).to eq(0.0)
      end
    end

    context "when passing run_at_cursor" do
      it "passes run_at_cursor through to find_job_to_lock" do
        run_at_cursor = "2024-01-01 00:00:00"
        allow(Que).to receive(:execute).and_call_original
        expect(Que).to receive(:execute).with(:find_job_to_lock, ["default", 0, run_at_cursor]).and_return([])
        adapter.lock_job_with_lock_database("default", 0, run_at_cursor)
      end
    end
  end
end
