require "spec_helper"

# Specs for the behaviour added by the mudynamics fork on top of couchrest_model.

class ForkParent < CouchRest::Model::Base
  use_database DB
  property :name
  property :counter, Integer, :default => 0
  before_save :track_before_save
  after_save :track_after_save
  attr_accessor :before_save_calls, :after_save_calls
  def track_before_save
    self.before_save_calls = (before_save_calls || 0) + 1
  end
  def track_after_save
    self.after_save_calls = (after_save_calls || 0) + 1
  end
end

class ForkChild < ForkParent
  property :child_only
end

class ForkSibling < ForkParent
  property :sibling_only
end

class ForkItem < CouchRest::Model::Base
  use_database DB
  property :name
  property :fork_owner_id
  find_by_attributes :name
  design do
    view :by_fork_owner_id
    view :by_name
  end
end

class ForkOwner < CouchRest::Model::Base
  use_database DB
  property :name
  has_many :fork_items, :class_name => 'ForkItem', :foreign_key => 'fork_owner_id',
                        :collection_of => 'fork_item_ids', :autosave => true
end

describe "mudynamics fork extensions" do

  before(:each) { reset_test_db! }

  describe "property inheritance" do
    it "should not leak subclass properties into the parent or siblings" do
      expect(ForkChild.properties_by_name).to have_key('child_only')
      expect(ForkParent.properties_by_name).not_to have_key('child_only')
      expect(ForkSibling.properties_by_name).not_to have_key('child_only')
      expect(ForkParent.properties.map(&:name)).not_to include('child_only')
      expect(ForkChild.properties.map(&:name)).to include('name', 'child_only')
    end
  end

  describe ".build_from_database" do
    it "should build the model, setting all attributes" do
      obj = ForkParent.build_from_database('_id' => '1', '_rev' => '1-abc', 'type' => 'ForkParent', 'name' => 'x')
      expect(obj).to be_a(ForkParent)
      expect(obj.id).to eq('1')
      expect(obj.name).to eq('x')
      expect(obj).not_to be_new
      expect(obj).not_to be_changed
    end

    it "should build a subclass from the type and return nil when unknown" do
      expect(ForkParent.build_from_database('type' => 'ForkChild')).to be_a(ForkChild)
      expect(ForkParent.build_from_database('type' => 'NoSuchModelAnywhere')).to be_nil
    end
  end

  describe ".exists?" do
    it "should check by id and type" do
      obj = ForkParent.create!(:name => 'a')
      expect(ForkParent.exists?(obj.id)).to be_truthy
      expect(ForkChild.exists?(obj.id)).to be_falsey
      expect(ForkParent.exists?('missing')).to be_falsey
    end
  end

  describe "saving" do
    it "should clear change information after save" do
      obj = ForkParent.new(:name => 'a')
      expect(obj).to be_changed
      obj.save
      expect(obj).not_to be_changed
      obj.name = 'b'
      expect(obj).to be_changed
      obj.save
      expect(obj).not_to be_changed
    end

    it "should retry on conflict using the latest revision" do
      obj = ForkParent.create!(:name => 'a')
      other = ForkParent.get(obj.id)
      other.name = 'other'
      other.save
      obj.name = 'mine'
      expect { obj.save }.not_to raise_error
      expect(ForkParent.get(obj.id).name).to eq('mine')
    end

    it "should give up after max retries" do
      obj = ForkParent.create!(:name => 'a')
      allow(obj.database).to receive(:save_doc).and_raise(CouchRest::Conflict.new(nil))
      allow(obj).to receive(:last_known_revision).and_return(nil)
      obj.name = 'changed'
      expect { obj.save }.to raise_error(CouchRest::Conflict)
    end
  end

  describe "#update_column" do
    it "should reload, apply the attributes and save" do
      obj = ForkParent.create!(:name => 'a')
      other = ForkParent.get(obj.id)
      other.counter = 5
      other.save
      expect(obj.update_column(:name => 'b')).to eq(obj)
      fresh = ForkParent.get(obj.id)
      expect(fresh.name).to eq('b')
      expect(fresh.counter).to eq(5)
    end
  end

  describe "#update_columns / #run_without_callbacks" do
    it "should save without running callbacks" do
      obj = ForkParent.create!(:name => 'a')
      obj.before_save_calls = obj.after_save_calls = 0
      obj.update_columns(:name => 'b')
      expect(obj.before_save_calls).to eq(0)
      expect(obj.after_save_calls).to eq(0)
      expect(ForkParent.get(obj.id).name).to eq('b')
    end

    it "should run callbacks again afterwards" do
      obj = ForkParent.create!(:name => 'a')
      obj.update_columns(:name => 'b')
      obj.before_save_calls = 0
      obj.update_attributes(:name => 'c')
      expect(obj.before_save_calls).to eq(1)
    end
  end

  describe "misc helpers" do
    it "#purge should only work on destroyed documents" do
      obj = ForkParent.create!(:name => 'a')
      expect(obj.purge).to be_falsey
    end

    it "#safe_reload should swallow errors" do
      obj = ForkParent.new(:name => 'a')
      expect(obj.safe_reload).to be_nil
    end

    it "#change_type should be defined" do
      expect(ForkParent.new).to respond_to(:change_type)
    end

    it "should expose _attachments as alias of attachments" do
      obj = ForkParent.new
      expect(obj._attachments).to equal(obj.attachments)
    end
  end

  describe "has_many" do
    it "should be tracked as associations and detect changes of children" do
      expect(ForkOwner.has_many_associations).to eq([:fork_items])
      owner = ForkOwner.create!(:name => 'o')
      expect(owner).not_to be_changed
      owner.fork_items = [{ 'name' => 'i1' }]
      expect(owner).to be_changed
    end

    it "should save children and the collection ids on save" do
      owner = ForkOwner.create!(:name => 'o')
      owner.fork_items = [{ 'name' => 'i1' }, { 'name' => 'i2' }]
      expect { owner.save }.not_to raise_error
      owner = ForkOwner.get(owner.id)
      expect(owner.fork_item_ids.size).to eq(2)
      expect(ForkItem.by_fork_owner_id(:key => owner.id).count).to eq(2)
    end
  end

end
