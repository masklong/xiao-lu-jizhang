"""账本和待办共用的版本与删除凭据，随原写入一起提交。"""

from uuid import uuid4


def changed(db, family, resource=None, uid=None):
    # 只在写入生效时推进版本，和业务数据一起提交或回滚。幂等重试不产生新版本。
    db.execute("""UPDATE families SET workspace_base=workspace_version,workspace_version=?,
                  changed_resource=?,changed_id=? WHERE selector=?""", (str(uuid4()), resource, uid, family))


def record_deletion(db, family, resource, uid):
    # 表名仅由业务模块指定，不能直接使用请求路径。
    db.execute(f"DELETE FROM {resource} WHERE family=? AND id=?", (family, uid))
    db.execute("INSERT INTO deleted_resources VALUES (?,?,?)", (family, resource, uid))
