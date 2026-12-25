#include "RARBookBridge.h"
#include <cassert>
#include <iostream>
#include <string>
int main() {
 for(const char *name : {"encrypted","encrypted_filenames","solid_encrypted","solid_encrypted_filenames"}) {
   std::string path=std::string("test/")+name+".rar";
   int status=-1;
   bool header=std::string(name).find("filenames")!=std::string::npos;
   auto *list=bev_rar_list(path.c_str(),nullptr,&status);
   if(header) { assert(!list && status==BEV_RAR_PASSWORD); }
   else { assert(list && bev_rar_count(list)==4); bev_rar_free_list(list); }
   list=bev_rar_list(path.c_str(),"password",&status);
   std::cout<<name<<" list "<<bev_rar_count(list)<<" status "<<status<<std::endl;
   assert(list && bev_rar_count(list)==4);
   for(size_t i=0;i<4;++i) {
     const char *nameOfFile=bev_rar_name(list,i);
     auto *data=bev_rar_extract(path.c_str(),std::string(name)=="encrypted"&&i==3?"password2":"password",i,nameOfFile,&status);
     std::cout<<"  "<<nameOfFile<<" "<<bev_rar_length(data)<<" status "<<status<<std::endl;
     assert(data && status==BEV_RAR_OK && bev_rar_length(data)==18);
     std::string content(reinterpret_cast<const char*>(bev_rar_bytes(data)),18);
     assert(content==std::string("This is from ")+nameOfFile);
     bev_rar_free_data(data);
     if(bev_rar_encrypted(list,i)) {
       data=bev_rar_extract(path.c_str(),"wrong",i,nameOfFile,&status);
       assert(!data && status==BEV_RAR_PASSWORD);
     }
   }
   bev_rar_free_list(list);
 }
 std::cout<<"RAR5 ALL PASSED"<<std::endl;
}
